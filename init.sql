CREATE TABLE IF NOT EXISTS alerts (
  id BIGSERIAL PRIMARY KEY,
  event_time TIMESTAMPTZ NOT NULL,
  src_ip INET NOT NULL,
  dest_ip INET NOT NULL,
  dest_port INTEGER,
  signature TEXT NOT NULL,
  category TEXT,
  severity SMALLINT,
  raw JSONB NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_alerts_event_time ON alerts (event_time DESC);