import hashlib
import json
import os
import signal
import time
from datetime import datetime

import psycopg
from confluent_kafka import Consumer
from psycopg.types.json import Jsonb

KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "kafka:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "suricata-alerts")
KAFKA_GROUP = os.getenv("KAFKA_GROUP", "netwatch-consumer")
BATCH_SIZE = 100

# Database settings come from the standard PG* environment variables
# (PGHOST, PGPORT, PGDATABASE, PGUSER, PGPASSWORD).

# Delivery from Kafka is at-least-once. The same alert can arrive more than
# once (after a restart, or when the same pcap is replayed), so every row
# carries a fingerprint of the alert and "ON CONFLICT DO NOTHING" silently
# drops repeats. flow_id is left out of the fingerprint because Suricata
# can assign a different flow_id on each run over the same traffic.
INSERT_SQL = """
INSERT INTO alerts
  (event_time, src_ip, dest_ip, dest_port, signature, category, severity, raw,
   flow_id, signature_id, proto, event_hash, is_decoder_event)
VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
ON CONFLICT DO NOTHING
"""

# Errors that mean "this one row is bad", as opposed to "the database is
# unreachable or misconfigured".
SKIPPABLE = (psycopg.errors.DataError, psycopg.errors.IntegrityError)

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


def parse_alert(value):
    """Turn one Kafka message (bytes) into a row tuple. Raises ValueError, KeyError or TypeError if unusable."""
    record = json.loads(value)
    if not isinstance(record, dict) or record.get("event_type") != "alert":
        raise ValueError("not an alert record")
    alert = record.get("alert") or {}
    event_time = datetime.fromisoformat(record["timestamp"])
    signature = alert.get("signature") or "unknown"
    dest_port = record.get("dest_port")
    severity = alert.get("severity")
    return (
        event_time,
        record.get("src_ip"),
        record.get("dest_ip"),
        int(dest_port) if dest_port is not None else None,
        signature,
        alert.get("category"),
        int(severity) if severity is not None else None,
        Jsonb(record),
        record.get("flow_id"),
        alert.get("signature_id"),
        record.get("proto"),
        fingerprint(record),
        signature.startswith("SURICATA "),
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
                    rows.append(parse_alert(msg.value()))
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
