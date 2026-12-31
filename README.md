# NetWatch

A home-lab pipeline that turns network attack alerts into a database table and a dashboard. A Suricata sensor watches traffic, its alerts travel through Kafka into Postgres, and Grafana reads them.

I am building it one stage at a time on a Windows 11 laptop, so each stage is tested before the next one starts. Everything uses free tools with low memory limits.

**Status: working end to end.** A live sensor feeds real alerts through Kafka into Postgres, and a Grafana dashboard shows them. A port scan and a burst of SSH connections, both run by me against my own lab, were detected and stored. These are simple tests from one machine, so this is a working proof and not a measure of coverage.

A second, optional feed watches this laptop's own Wi-Fi traffic and shows it live next to the alerts. It only sees traffic to and from the laptop it runs on, and it has not caught an attack. See stage 8 below.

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
| Grafana | Bound to `127.0.0.1` and connected as a read-only database user. The dashboard in `grafana/netwatch-dashboard.json` has eight panels and hides decoder warnings |

### The Wi-Fi feed (optional)

```text
Windows host
------------------------------------------------------------------------------------------------
dumpcap  ->  30-second .pcap files  ->  Suricata  ->  eve.json  ->  shipper  ->  Kafka  ->  consumers  ->  Postgres  ->  Grafana
(records)    (wifi-live.ps1 hands over)  (container)   (log file)    (two topics)           (two tables)
```

| Part | What it does |
| --- | --- |
| `wifi-live.ps1` | Starts `dumpcap` on the Wi-Fi adapter, writes a new file every 30 seconds, hands finished files to Suricata and deletes old ones |
| `docker-compose.wifi.yml` | Add-on for `docker-compose.yml`. Runs Suricata on the capture files and a second shipper and consumer, all behind the `wifi` profile |
| Shipper | Sends alerts to the `suricata-alerts` topic. It sends a summary of normal traffic (connections, DNS lookups, TLS server names) to a second topic, `suricata-traffic`. It skips Suricata's own `SURICATA ...` warnings for this feed |
| `traffic-consumer/` | Reads `suricata-traffic` and writes the `traffic` table, skipping duplicates |
| `grafana/netwatch-traffic-dashboard.json` | The live traffic dashboard: lookups and secure connections per minute, data per minute, destination names, and the alerts |

## Stages

| Stage | What it adds | Status |
| --- | --- | --- |
| 1 | Postgres and Grafana, with a read-only database user | Done |
| 2 | Suricata replaying a packet capture, with the Emerging Threats rules | Done |
| 3 | Kafka and a shipper that sends new alerts into it | Done |
| 4 | A consumer that writes alerts to Postgres without duplicates | Done |
| 5 | A live Suricata sensor on its own Linux VM | Done, with two real detections |
| 6 | Attack tests against my own lab: a port scan and rapid SSH connections | Done. Both were detected and stored |
| 7 | The Grafana dashboard, and a pull that starts when I sign in | Done. The sign-in start has not been tried after a real restart |
| 8 | A live view of this laptop's own Wi-Fi traffic, next to the alerts | Done. It ran for about an hour while I browsed |

## What is proven and what is not

Proven:
- Alerts move reliably from `eve.json` to Postgres, with no loss and no duplicates, including after restarts.
- The database users are separated: `grafana_reader` can only `SELECT`, and `netwatch_writer` can only `INSERT` into `alerts`.
- The live sensor captured traffic with no dropped packets, and real detections reached the database.
- An Nmap SYN scan against the sensor raised the `ET SCAN NMAP -sS window 1024` count from 1 to 2 within 30 seconds, and eight quick failed SSH connections raised `ET SCAN Potential SSH Scan` from 0 to 1. Both travelled the whole pipeline.
- The dashboard's first tile and its Recent alerts table agree: 13 real alerts over 24 hours.
- The Wi-Fi feed ran for about an hour. Over 100 capture files went through Suricata, DNS lookups and TLS server names reached the dashboard within seconds, and the data volumes followed a few minutes later when connections ended.

Not proven yet:
- Coverage. Every test was a simple attack run by me from one lab machine against one sensor.
- A real password-guessing tool. The SSH rule looks for a burst of connections to port 22, and I have not run a guessing tool.
- The pull starting at sign-in after a real Windows restart. I started the same scheduled task by hand and it worked.
- The dashboard separating replayed alerts from live ones. Both are in the same table and the dashboard does not tell them apart yet.
- Memory use with the live pull and the dashboard running. I measured it only for the replay stage.
- Any real attack on the laptop. The only alerts the Wi-Fi feed raised were a repeating `ET HUNTING Single NULL Byte Port 443` from the laptop to one cloud address and a Windows connection test. Both have the lowest severity, and I have not yet identified which program sends the first.
- Coverage of the home network. The capture sees only traffic to and from this laptop, because a normal Wi-Fi adapter cannot see other devices' traffic.
- Unattended use. The capture runs in a console window that pauses if you click in it, and nothing deletes old rows from the `traffic` table yet.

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
| `install-pull-task.ps1` | Registers a Windows scheduled task that runs the pull hidden when you sign in |
| `import-dashboard.ps1` | Imports the dashboard into Grafana through its API. Reads the admin login from your local `.env` and never prints it |
| `grafana/netwatch-dashboard.json` | The dashboard: four number tiles, one chart, three tables. The data source is chosen at import time |
| `grafana/netwatch-traffic-dashboard.json` | The live traffic dashboard for the Wi-Fi feed |
| `migrate-traffic.sql` | Creates the `traffic` table and its permissions. Safe to run more than once |
| `wifi-live.ps1` | Records the laptop's Wi-Fi traffic in 30-second files and hands them to Suricata |
| `docker-compose.wifi.yml` | The Wi-Fi feed's services, behind the `wifi` profile |
| `traffic-consumer/` | The Kafka-to-Postgres service for the traffic table |
| `consumer/` | The Kafka-to-Postgres service |
| `shipper/` | The `eve.json`-to-Kafka service. Optional settings route traffic summaries to a second topic and skip chosen alert names |
| `suricata-rules/local.rules` | Two test rules, one for ICMP echo requests and one for DNS queries |

## Getting started

1. Copy `.env.example` to `.env` and fill in your own passwords. Use letters and numbers only, at least 12 characters.
2. Start the stack with `docker compose up -d`.
3. To replay a capture, run the Suricata service, which sits behind the `replay` profile: `docker compose --profile replay up suricata-replay`.
4. For live capture, build the sensor VM, install Suricata on it, and run `pull-sensor.ps1`. The write-up above walks through each step.
5. To start the pull when you sign in, run `install-pull-task.ps1`. To stop it, stop the task first with `Stop-ScheduledTask -TaskName NetWatch-Pull`, because the loop starts a new connection within five seconds if only `ssh` is ended.
6. To load the dashboard, run `import-dashboard.ps1` with Grafana up. You need a PostgreSQL data source that connects as the read-only user.
7. To try the Wi-Fi feed (needs Wireshark with Npcap installed, for `dumpcap`):
   1. Create the table: `Get-Content -Raw migrate-traffic.sql | docker exec -i netwatch_postgres psql -U netwatchuser -d netwatch -v ON_ERROR_STOP=1`
   2. Create the topic: `docker exec netwatch_kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --create --if-not-exists --topic suricata-traffic --partitions 1 --replication-factor 1`
   3. List the adapters with `& "C:\Program Files\Wireshark\dumpcap.exe" -D`, then start recording in its own window: `.\wifi-live.ps1 -Interface <number> -Minutes 60`
   4. Start the services: `docker compose -f docker-compose.yml -f docker-compose.wifi.yml --profile wifi up -d --build suricata-wifi shipper-wifi traffic-consumer`
   5. Import `grafana/netwatch-traffic-dashboard.json` with `.\import-dashboard.ps1 -File netwatch-traffic-dashboard.json`
   6. To stop: Ctrl+C in the recording window, then `docker compose -f docker-compose.yml -f docker-compose.wifi.yml --profile wifi stop suricata-wifi shipper-wifi traffic-consumer`

## Security notes

- Postgres and Kafka publish no ports. Only Grafana is published, and only on `127.0.0.1`.
- Passwords live in `.env`, which is ignored by git. Never commit it.
- The sensor's pull key is locked to a single command, so it cannot open a shell or forward a port.
- The decoder warnings Suricata raises on malformed packets are stored but flagged, so they do not look like attacks.
- Capture files hold the full contents of your own network traffic. They are ignored by git and deleted after 20 minutes. Never commit or share them, or the Suricata logs.
- The traffic table lists the sites the laptop talks to. Treat it as private, and mask names and addresses in anything you publish.
- Only run attack tests against machines you own.
