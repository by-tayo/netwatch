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
