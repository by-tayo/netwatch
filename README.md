# NetWatch

A home-lab that turns network attack alerts into a database table and a dashboard. A Suricata sensor watches traffic, its alerts travel through Kafka into Postgres, and Grafana reads them.

I am building it one stage at a time on a Windows 11 laptop, so each stage is tested before the next one starts. Everything uses free tools with low memory limits.

**Status: in progress.** A live sensor feeds real alerts into the pipeline. Port-scan detection is not confirmed yet, and the Grafana dashboard is not built.

Full write-up with screenshots, configuration, and a page on everything that went wrong: https://www.bytayo.com/labs/netwatch/

## How it works

```text
Sensor VM            Windows host (Docker Desktop)
---------            ----------------------------------------------------------------
Suricata  ->  SSH pull  ->  eve.json  ->  shipper  ->  Kafka  ->  consumer  ->  Postgres  ->  Grafana
(detects)    (copies)      (log file)    (tails it)   (holds)    (writes)      (stores)     (shows)
```

| Part | What it does |
| --- | --- |
| Suricata | Inspects traffic and writes one JSON line per alert to `eve.json`. Version 7.0 in a container for packet-capture replay, and version 8.0 on the live sensor VM |
| Pull script | `pull-sensor.ps1` streams the sensor's `eve.json` to the host over SSH, using a key that is restricted to that one command |
| Shipper | `shipper/ship.py` follows `eve.json` and sends alert lines to Kafka |
| Kafka | Apache Kafka 4.3.1, one node in KRaft mode, holding alerts between the shipper and the consumer |
| Consumer | `consumer/consume.py` reads the topic in batches and writes to Postgres, skipping duplicates |
| Postgres | PostgreSQL 16 with an `alerts` table |
| Grafana | Bound to `127.0.0.1` and connected as a read-only database user |

## Stages

| Stage | What it adds | Status |
| --- | --- | --- |
| 1 | Postgres and Grafana, with a read-only database user | Done |
| 2 | Suricata replaying a packet capture, with the Emerging Threats rules | Done |
| 3 | Kafka and a shipper that sends new alerts into it | Done |
| 4 | A consumer that writes alerts to Postgres without duplicates | Done |
| 5 | A live Suricata sensor on its own Linux VM | Done, with two real detections |
| 6 | Attack tests against my own lab, then the Grafana dashboard | In progress |

## What is proven and what is not

Proven:
- Alerts move reliably from `eve.json` to Postgres, with no loss and no duplicates, including after restarts.
- The database users are separated: `grafana_reader` can only `SELECT`, and `netwatch_writer` can only `INSERT` into `alerts`.
- The live sensor captured traffic with no dropped packets, and two real detections reached the database.

Not proven yet:
- Port-scan detection. Two Nmap scans produced no scan alert in the database. I have fixed two likely causes and still need to confirm the alert appears.
- A password-guessing test.
- The dashboard, which does not exist yet.

## Files

| Path | Purpose |
| --- | --- |
| `docker-compose.yml` | The services and their memory limits |
| `.env.example` | The names of the settings the stack needs, with no real values |
| `init.sql` | Creates the `alerts` table the first time the database starts |
| `migrate-stage4.sql` | Makes address columns optional and adds the fields the consumer uses. Safe to run more than once |
| `create-writer.ps1` | Creates the `netwatch_writer` user and adds its password to `.env` without printing it |
| `create-sensor-vm.ps1` | Builds the Hyper-V VM for the live sensor |
| `pull-sensor.ps1` | Pulls the sensor's alert log to the host and reconnects if the link drops |
| `consumer/` | The Kafka-to-Postgres service |
| `shipper/` | The `eve.json`-to-Kafka service |
| `suricata-rules/local.rules` | Two test rules, one for ICMP echo requests and one for DNS queries |

## Getting started

1. Copy `.env.example` to `.env` and fill in your own passwords.
2. Start the stack with `docker compose up -d`.
3. To replay a capture, run the Suricata service, which sits behind the `replay` profile: `docker compose --profile replay up suricata-replay`.
4. For live capture, build the sensor VM, install Suricata on it, and run `pull-sensor.ps1`. The write-up above walks through each step.

## Security notes

- Postgres and Kafka publish no ports. Only Grafana is published, and only on `127.0.0.1`.
- Passwords live in `.env`, which is ignored by git. Never commit it.
- The sensor's pull key is locked to a single command, so it cannot open a shell or forward a port.
- The decoder warnings Suricata raises on malformed packets are stored but flagged, so they do not look like attacks.
- Only run attack tests against machines you own.
