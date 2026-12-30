import json
import os
import signal
import time

from confluent_kafka import Producer

KAFKA_BOOTSTRAP = os.getenv("KAFKA_BOOTSTRAP", "kafka:9092")
KAFKA_TOPIC = os.getenv("KAFKA_TOPIC", "suricata-alerts")
EVE_PATH = os.getenv("EVE_PATH", "/logs/eve.json")

# NOTE: delivery is at-least-once. Every time a new eve.json appears (for
# example after a replay) the whole file is sent, and a restart of this
# container starts again from the beginning of the current file. The Stage 4
# consumer must therefore remove duplicates.

running = True
stats = {"lines": 0, "sent": 0, "skipped": 0, "errors": 0}


def stop(signum, frame):
    global running
    running = False


signal.signal(signal.SIGTERM, stop)
signal.signal(signal.SIGINT, stop)


def on_delivery(err, msg):
    if err is not None:
        stats["errors"] += 1
        print("Delivery failed: %s" % err, flush=True)


def connect():
    while running:
        try:
            producer = Producer({"bootstrap.servers": KAFKA_BOOTSTRAP, "linger.ms": 50})
            producer.list_topics(timeout=5)
            print("Connected to Kafka at %s" % KAFKA_BOOTSTRAP, flush=True)
            return producer
        except Exception as exc:
            print("Kafka not reachable yet (%s). Retrying in 5 seconds." % exc, flush=True)
            time.sleep(5)
    return None


def handle_line(producer, raw):
    line = raw.strip()
    if not line:
        return
    stats["lines"] += 1
    try:
        record = json.loads(line)
    except ValueError:
        stats["skipped"] += 1
        return
    if not isinstance(record, dict) or record.get("event_type") != "alert":
        stats["skipped"] += 1
        return
    while running:
        try:
            producer.produce(KAFKA_TOPIC, value=line, on_delivery=on_delivery)
            stats["sent"] += 1
            break
        except BufferError:
            producer.poll(1)
    producer.poll(0)


def follow(producer):
    f = None
    pos = 0
    buf = b""
    last_report = time.time()
    last_shown = None
    while running:
        if f is None:
            if not os.path.exists(EVE_PATH):
                time.sleep(1)
            else:
                f = open(EVE_PATH, "rb")
                pos = 0
                buf = b""
                print("Opened %s" % EVE_PATH, flush=True)
        if f is not None:
            try:
                replaced = os.stat(EVE_PATH).st_size < pos
            except FileNotFoundError:
                replaced = True
            if replaced:
                f.close()
                f = None
                print("eve.json was removed or truncated; starting over.", flush=True)
                continue
            chunk = f.read(65536)
            if chunk:
                pos += len(chunk)
                buf += chunk
                parts = buf.split(b"\n")
                buf = parts.pop()      # incomplete last line stays in the buffer
                for part in parts:
                    handle_line(producer, part)
            else:
                producer.poll(0.2)
                time.sleep(0.3)
        now = time.time()
        if now - last_report >= 10:
            last_report = now
            shown = dict(stats)
            if shown != last_shown:
                last_shown = shown
                print("lines read: %(lines)d  alerts sent: %(sent)d  skipped: %(skipped)d  errors: %(errors)d" % shown, flush=True)


def main():
    producer = connect()
    if producer is None:
        return
    try:
        follow(producer)
    finally:
        print("Stopping: flushing messages to Kafka.", flush=True)
        producer.flush(10)


if __name__ == "__main__":
    main()
