-- NetWatch stage 4 migration. Safe to run more than once.
ALTER TABLE alerts ALTER COLUMN src_ip DROP NOT NULL;
ALTER TABLE alerts ALTER COLUMN dest_ip DROP NOT NULL;
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS flow_id BIGINT;
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS signature_id INTEGER;
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS proto TEXT;
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS event_hash TEXT;
ALTER TABLE alerts ADD COLUMN IF NOT EXISTS is_decoder_event BOOLEAN NOT NULL DEFAULT FALSE;
CREATE UNIQUE INDEX IF NOT EXISTS idx_alerts_event_hash ON alerts (event_hash);
CREATE INDEX IF NOT EXISTS idx_alerts_signature ON alerts (signature);
