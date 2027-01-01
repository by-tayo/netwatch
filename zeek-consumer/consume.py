import hashlib
import json
import os
import signal
import time
from datetime import datetime, timezone

import psycopg
from confluent_kafka import Consumer

KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "kafka:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "zeek-logs")
KAFKA_GROUP = os.getenv("KAFKA_GROUP", "netwatch-zeek")
BATCH_SIZE = 200

# Database settings come from the standard PG* environment variables.

# Delivery from Kafka is at-least-once, so every row carries a fingerprint and
# "ON CONFLICT DO NOTHING" drops repeats. The fingerprint covers Zeek's own record only
# (not the "source" label), so loading the same capture twice adds nothing.
CONN_SQL = """
INSERT INTO zeek_conn
  (event_time, source, uid, src_ip, src_port, dest_ip, dest_port, proto, service,
   duration, bytes_out, bytes_in, pkts_out, pkts_in, conn_state, history, event_hash)
VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
ON CONFLICT DO NOTHING
"""

DNS_SQL = """
INSERT INTO zeek_dns
  (event_time, source, uid, src_ip, src_port, dest_ip, dest_port, proto,
   query, qtype_name, rcode_name, answers, event_hash)
VALUES (%s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s, %s)
ON CONFLICT DO NOTHING
"""

SKIPPABLE = (psycopg.errors.DataError, psycopg.errors.IntegrityError)

running = True
stats = {"received": 0, "inserted": 0, "duplicates": 0, "bad": 0}


def stop(signum, frame):
    global running
    running = False


signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)


def fingerprint(record):
    text = json.dumps(record, sort_keys=True, separators=(",", ":"))
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def as_int(value):
    return int(value) if value is not None else None


def as_float(value):
    return float(value) if value is not None else None


def as_text(value):
    if value is None:
        return None
    text = str(value).strip()
    return text or None


def zeek_time(value):
    """Zeek writes time as seconds since 1970 (a number). Returns a UTC datetime."""
    return datetime.fromtimestamp(float(value), tz=timezone.utc)


def parse_message(value):
    """Turn one Kafka message into ('conn' or 'dns', row tuple).
    Raises ValueError, KeyError or TypeError if the message is unusable."""
    message = json.loads(value)
    if not isinstance(message, dict):
        raise ValueError("not a JSON object")
    kind = message.get("log")
    record = message.get("record")
    source = as_text(message.get("source"))
    if kind not in ("conn", "dns") or not isinstance(record, dict):
        raise ValueError("unexpected message shape (log=%r)" % kind)

    common = (
        zeek_time(record["ts"]),
        source,
        as_text(record.get("uid")),
        record.get("id.orig_h"),
        as_int(record.get("id.orig_p")),
        record.get("id.resp_h"),
        as_int(record.get("id.resp_p")),
        as_text(record.get("proto")),
    )
    digest = fingerprint(record)

    if kind == "conn":
        row = common + (
            as_text(record.get("service")),
            as_float(record.get("duration")),
            as_int(record.get("orig_bytes")),
            as_int(record.get("resp_bytes")),
            as_int(record.get("orig_pkts")),
            as_int(record.get("resp_pkts")),
            as_text(record.get("conn_state")),
            as_text(record.get("history")),
            digest,
        )
        return "conn", row

    query = as_text(record.get("query"))
    if query:
        query = query.rstrip(".").lower()
    answers = record.get("answers")
    if answers is not None:
        if not isinstance(answers, list):
            raise ValueError("answers is not a list")
        answers = [str(a) for a in answers]
    row = common + (
        query,
        as_text(record.get("qtype_name")),
        as_text(record.get("rcode_name")),
        answers,
        digest,
    )
    return "dns", row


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


def store(conn, sql, rows):
    inserted = 0
    with conn.transaction():
        with conn.cursor() as cur:
            for row in rows:
                cur.execute(sql, row)
                inserted += cur.rowcount
    return inserted


def store_each(conn, sql, rows):
    inserted = 0
    bad = 0
    for row in rows:
        try:
            with conn.transaction():
                with conn.cursor() as cur:
                    cur.execute(sql, row)
                    inserted += cur.rowcount
        except SKIPPABLE as exc:
            bad += 1
            print("Skipping a row the database rejected: %s" % exc, flush=True)
    return inserted, bad


def write_rows(conn, sql, rows):
    """Write rows. Returns (conn, ok). ok is False only if we were told to stop first."""
    while running:
        try:
            try:
                inserted = store(conn, sql, rows)
                bad = 0
            except SKIPPABLE:
                inserted, bad = store_each(conn, sql, rows)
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
            conn_rows = []
            dns_rows = []
            for msg in msgs:
                if msg.error():
                    print("Kafka error: %s" % msg.error(), flush=True)
                    continue
                stats["received"] += 1
                try:
                    kind, row = parse_message(msg.value())
                except (ValueError, KeyError, TypeError) as exc:
                    stats["bad"] += 1
                    print("Skipping an unreadable message (offset %s): %s" % (msg.offset(), exc), flush=True)
                    continue
                (conn_rows if kind == "conn" else dns_rows).append(row)
            ok = True
            if conn_rows:
                conn, ok = write_rows(conn, CONN_SQL, conn_rows)
            if dns_rows and ok:
                conn, ok = write_rows(conn, DNS_SQL, dns_rows)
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
