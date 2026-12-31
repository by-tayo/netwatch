import hashlib
import json
import os
import signal
import time
from datetime import datetime

import psycopg
from confluent_kafka import Consumer

KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "kafka:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "suricata-traffic")
KAFKA_GROUP = os.getenv("KAFKA_GROUP", "netwatch-traffic")
BATCH_SIZE = 200

# Database settings come from the standard PG* environment variables.

# Same idea as the alert consumer: delivery is at-least-once, so every row carries
# a fingerprint and "ON CONFLICT DO NOTHING" drops repeats. flow_id is left out
# of the fingerprint because Suricata can number the same flow differently on
# another run over the same capture files.
INSERT_SQL = """
INSERT INTO traffic
  (event_time, kind, src_ip, src_port, dest_ip, dest_port, proto, app_proto,
   bytes_out, bytes_in, pkts_out, pkts_in, name, event_hash)
VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
ON CONFLICT DO NOTHING
"""

SKIPPABLE = (psycopg.errors.DataError, psycopg.errors.IntegrityError)
KINDS = ("flow", "dns", "tls")

running = True
stats = {"received": 0, "inserted": 0, "duplicates": 0, "bad": 0}


def stop(signum, frame):
    global running
    running = False


signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)


def fingerprint(record):
    identity = {k: v for k, v in record.items() if k != "flow_id"}
    text = json.dumps(identity, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def as_int(value):
    return int(value) if value is not None else None


def parse_traffic(value):
    """Turn one Kafka message into a row tuple. Raises ValueError, KeyError or TypeError if unusable."""
    record = json.loads(value)
    if not isinstance(record, dict):
        raise ValueError("not a JSON object")
    kind = record.get("event_type")
    if kind not in KINDS:
        raise ValueError("unexpected event type %r" % kind)
    event_time = datetime.fromisoformat(record["timestamp"])
    flow = record.get("flow") or {}
    name = None
    if kind == "dns":
        name = (record.get("dns") or {}).get("rrname")
    elif kind == "tls":
        name = (record.get("tls") or {}).get("sni")
    if name:
        name = str(name).strip().rstrip(".").lower() or None
    return (
        event_time,
        kind,
        record.get("src_ip"),
        as_int(record.get("src_port")),
        record.get("dest_ip"),
        as_int(record.get("dest_port")),
        record.get("proto"),
        record.get("app_proto"),
        as_int(flow.get("bytes_toserver")),
        as_int(flow.get("bytes_toclient")),
        as_int(flow.get("pkts_toserver")),
        as_int(flow.get("pkts_toclient")),
        name,
        fingerprint(record),
    )


def connect_db():
    while running:
        try:
            conn = psycopg.connect(connect_timeout=5)
            print("Connected to Postgres", flush=True)
            return conn
        except psycopg.Error as exc:
            print("Postgres not reachable yet (%s). Retrying in 5 seconds." % exc, flush=True)
            time.sleep(5)
    return None


def store(conn, rows):
    inserted = 0
    with conn.transaction():
        with conn.cursor() as cur:
            for row in rows:
                cur.execute(INSERT_SQL, row)
                inserted += cur.rowcount
    return inserted


def store_each(conn, rows):
    inserted = 0
    bad = 0
    for row in rows:
        try:
            with conn.transaction():
                with conn.cursor() as cur:
                    cur.execute(INSERT_SQL, row)
                    inserted += cur.rowcount
        except SKIPPABLE as exc:
            bad += 1
            print("Skipping a row the database rejected: %s" % exc, flush=True)
    return inserted, bad


def write_rows(conn, rows):
    """Write rows. Returns (conn, ok). ok is False only if we were told to stop first."""
    while running:
        try:
            try:
                inserted = store(conn, rows)
                bad = 0
            except SKIPPABLE:
                inserted, bad = store_each(conn, rows)
            stats["inserted"] += inserted
            stats["bad"] += bad
            stats["duplicates"] += len(rows) - inserted - bad
            return conn, True
        except psycopg.Error as exc:
            print("Database error: %s. Reconnecting in 5 seconds (nothing is lost; Kafka keeps the messages)." % exc, flush=True)
            try:
                conn.close()
            except Exception:
                pass
            time.sleep(5)
            conn = connect_db()
            if conn is None:
                return None, False
    return conn, False


def main():
    consumer = Consumer({
        "bootstrap.servers": KAFKA_BOOTSTRAP,
        "group.id": KAFKA_GROUP,
        "auto.offset.reset": "earliest",
        "enable.auto.commit": False,
    })
    consumer.subscribe([KAFKA_TOPIC])
    conn = connect_db()
    last_report = time.time()
    last_shown = None
    try:
        while running and conn is not None:
            msgs = consumer.consume(num_messages=BATCH_SIZE, timeout=1.0)
            rows = []
            for msg in msgs:
                if msg.error():
                    print("Kafka error: %s" % msg.error(), flush=True)
                    continue
                stats["received"] += 1
                try:
                    rows.append(parse_traffic(msg.value()))
                except (ValueError, KeyError, TypeError) as exc:
                    stats["bad"] += 1
                    print("Skipping an unreadable message (offset %s): %s" % (msg.offset(), exc), flush=True)
            ok = True
            if rows:
                conn, ok = write_rows(conn, rows)
            if msgs and ok:
                consumer.commit(asynchronous=False)
            now = time.time()
            if now - last_report >= 10:
                last_report = now
                shown = dict(stats)
                if shown != last_shown:
                    last_shown = shown
                    print("received: %(received)d  inserted: %(inserted)d  duplicates: %(duplicates)d  bad: %(bad)d" % shown, flush=True)
    finally:
        print("Stopping.", flush=True)
        consumer.close()
        if conn is not None:
            conn.close()


if __name__ == "__main__":
    main()
