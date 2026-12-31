-- NetWatch traffic table. Safe to run more than once.
-- Holds a summary of normal traffic (connections, DNS lookups, TLS server names)
-- next to the alerts table.
CREATE TABLE IF NOT EXISTS traffic (
  id         BIGSERIAL PRIMARY KEY,
  event_time TIMESTAMPTZ NOT NULL,
  kind       TEXT NOT NULL,
  src_ip     INET,
  src_port   INTEGER,
  dest_ip    INET,
  dest_port  INTEGER,
  proto      TEXT,
  app_proto  TEXT,
  bytes_out  BIGINT,
  bytes_in   BIGINT,
  pkts_out   BIGINT,
  pkts_in    BIGINT,
  name       TEXT,
  event_hash TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_traffic_event_hash ON traffic (event_hash);
CREATE INDEX IF NOT EXISTS idx_traffic_time ON traffic (event_time DESC);
CREATE INDEX IF NOT EXISTS idx_traffic_kind_time ON traffic (kind, event_time DESC);

DO $$
BEGIN
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'grafana_reader') THEN
    GRANT SELECT ON TABLE traffic TO grafana_reader;
  END IF;
  IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'netwatch_writer') THEN
    GRANT INSERT ON TABLE traffic TO netwatch_writer;
    GRANT USAGE ON SEQUENCE traffic_id_seq TO netwatch_writer;
  END IF;
END
$$;
