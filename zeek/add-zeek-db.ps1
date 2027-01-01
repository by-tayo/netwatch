# add-zeek-db.ps1
# NetWatch + Zeek, step 2a: make room for Zeek's logs in the database and in Kafka.
#   - two new Postgres tables: zeek_conn (connections) and zeek_dns (DNS lookups)
#   - one new Kafka topic: zeek-logs
# Nothing else is changed or restarted. It is safe to run more than once.
# Lives in the zeek folder. Run it from a saved file, from the netwatch folder:  .\zeek\add-zeek-db.ps1

# Docker writes progress to the error stream, so errors are checked through exit codes, not 'Stop'.
$ErrorActionPreference = 'Continue'
$root = 'C:\Users\tayo\netwatch'

function Say($msg, $color = 'White') { Write-Host $msg -ForegroundColor $color }

# ---------- 1. Checks ----------
if (-not (Test-Path $root)) { Say "Project folder not found: $root" Red; return }
Set-Location $root

docker info *> $null
if ($LASTEXITCODE -ne 0) { Say 'Docker is not answering. Start Docker Desktop and run this again.' Red; return }

foreach ($c in @('netwatch_postgres', 'netwatch_kafka')) {
    $up = docker ps --filter "name=$c" --filter 'status=running' --format '{{.Names}}'
    if ($up -ne $c) { Say "$c is not running. Run: docker compose up -d postgres kafka  (then run this again)" Red; return }
}
Say 'Checks passed.' Green

# ---------- 2. Write the database change into the project folder ----------
$migration = @'
-- NetWatch Zeek tables. Safe to run more than once.
-- zeek_conn: one row per connection Zeek saw (from conn.log)
-- zeek_dns:  one row per DNS lookup Zeek saw (from dns.log)
-- "source" says which capture or run a row came from, so offline replays and live data can be told apart.

CREATE TABLE IF NOT EXISTS zeek_conn (
  id         BIGSERIAL PRIMARY KEY,
  event_time TIMESTAMPTZ NOT NULL,
  source     TEXT,
  uid        TEXT,
  src_ip     INET,
  src_port   INTEGER,
  dest_ip    INET,
  dest_port  INTEGER,
  proto      TEXT,
  service    TEXT,
  duration   DOUBLE PRECISION,
  bytes_out  BIGINT,
  bytes_in   BIGINT,
  pkts_out   BIGINT,
  pkts_in    BIGINT,
  conn_state TEXT,
  history    TEXT,
  event_hash TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_zeek_conn_event_hash ON zeek_conn (event_hash);
CREATE INDEX IF NOT EXISTS idx_zeek_conn_time ON zeek_conn (event_time DESC);

CREATE TABLE IF NOT EXISTS zeek_dns (
  id         BIGSERIAL PRIMARY KEY,
  event_time TIMESTAMPTZ NOT NULL,
  source     TEXT,
  uid        TEXT,
  src_ip     INET,
  src_port   INTEGER,
  dest_ip    INET,
  dest_port  INTEGER,
  proto      TEXT,
  query      TEXT,
  qtype_name TEXT,
  rcode_name TEXT,
  answers    TEXT[],
  event_hash TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_zeek_dns_event_hash ON zeek_dns (event_hash);
CREATE INDEX IF NOT EXISTS idx_zeek_dns_time ON zeek_dns (event_time DESC);

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'grafana_reader') THEN
    GRANT SELECT ON TABLE zeek_conn, zeek_dns TO grafana_reader;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'netwatch_writer') THEN
    GRANT INSERT ON TABLE zeek_conn, zeek_dns TO netwatch_writer;
    GRANT USAGE ON SEQUENCE zeek_conn_id_seq, zeek_dns_id_seq TO netwatch_writer;
  END IF;
END
$$;
'@
Set-Content -Path 'migrate-zeek.sql' -Value $migration -Encoding ASCII -ErrorAction Stop
Say 'Wrote migrate-zeek.sql.' Green

# ---------- 3. Apply it ----------
Say 'Creating the Zeek tables...' Cyan
Get-Content -Raw 'migrate-zeek.sql' | docker exec -i netwatch_postgres psql -U netwatchuser -d netwatch -v ON_ERROR_STOP=1 -q
if ($LASTEXITCODE -ne 0) { Say 'The database change failed. Nothing else was changed. Paste the message above.' Red; return }

# ---------- 4. Kafka topic ----------
Say 'Creating the Kafka topic zeek-logs...' Cyan
docker exec netwatch_kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --create --if-not-exists --topic zeek-logs --partitions 1 --replication-factor 1
if ($LASTEXITCODE -ne 0) { Say 'Could not create the topic. Paste the message above.' Red; return }

# ---------- 5. Show the result ----------
Say '--- Zeek tables in the database:' Cyan
docker exec netwatch_postgres psql -U netwatchuser -d netwatch -c "select table_name, (select count(*) from information_schema.columns c where c.table_name = t.table_name) as columns from information_schema.tables t where table_schema = 'public' and table_name like 'zeek_%' order by table_name;"

Say '--- Kafka topics:' Cyan
docker exec netwatch_kafka /opt/kafka/bin/kafka-topics.sh --bootstrap-server localhost:9092 --list

Say 'Done. Tell me in words: did you see zeek_conn and zeek_dns, and the topic zeek-logs?' Green
