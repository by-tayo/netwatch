"""Send Zeek's conn.log and dns.log (JSON lines) into Kafka, once, then exit.

Runs as a short-lived container inside the NetWatch Docker network (Kafka publishes no ports).
Each Kafka message looks like: {"log": "conn", "source": "<run folder name>", "record": {...Zeek's own fields...}}
"""
import json
import os
import sys

from confluent_kafka import Producer

KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "kafka:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "zeek-logs")
ZEEK_DIR = os.getenv("ZEEK_DIR", "/zeek-run")
ZEEK_SOURCE = os.getenv("ZEEK_SOURCE", "zeek-offline")
LOG_TYPES = [t.strip() for t in os.getenv("LOG_TYPES", "conn,dns").split(",") if t.strip()]

counts = {"sent": 0, "failed": 0, "bad_lines": 0}


def delivered(err, msg):
    if err is not None:
        counts["failed"] += 1
        print("Delivery failed: %s" % err, flush=True)
    else:
        counts["sent"] += 1


def main():
    if not os.path.isdir(ZEEK_DIR):
        print("Zeek folder not found inside the container: %s" % ZEEK_DIR, flush=True)
        return 2

    producer = Producer({
        "bootstrap.servers": KAFKA_BOOTSTRAP,
        "acks": "all",
        "enable.idempotence": True,
    })

    per_type = {}
    for log_type in LOG_TYPES:
        path = os.path.join(ZEEK_DIR, log_type + ".log")
        if not os.path.isfile(path):
            print("No %s.log in this run (that can be normal). Skipping." % log_type, flush=True)
            continue
        queued = 0
        with open(path, "r", encoding="utf-8") as handle:
            for line in handle:
                line = line.strip()
                if not line or line.startswith("#"):
                    continue
                try:
                    record = json.loads(line)
                    if not isinstance(record, dict):
                        raise ValueError("not an object")
                except ValueError:
                    counts["bad_lines"] += 1
                    continue
                payload = json.dumps({"log": log_type, "source": ZEEK_SOURCE, "record": record},
                                     separators=(",", ":"))
                while True:
                    try:
                        producer.produce(KAFKA_TOPIC, value=payload.encode("utf-8"), on_delivery=delivered)
                        break
                    except BufferError:
                        producer.poll(0.5)
                producer.poll(0)
                queued += 1
        per_type[log_type] = queued
        print("Queued %d lines from %s.log" % (queued, log_type), flush=True)

    remaining = producer.flush(30)
    if remaining:
        print("Timed out with %d messages not delivered." % remaining, flush=True)
        return 1
    print("Sent: %(sent)d  failed: %(failed)d  unreadable lines skipped: %(bad_lines)d" % counts, flush=True)
    return 1 if counts["failed"] else 0


if __name__ == "__main__":
    sys.exit(main())
