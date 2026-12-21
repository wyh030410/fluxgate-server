-- Loaded only by the explicit isolated cutover preparation command.
CREATE TABLE IF NOT EXISTS cutover_import_receipts (
  source_instance TEXT NOT NULL,
  entity_type TEXT NOT NULL,
  source_id BIGINT NOT NULL,
  target_id BIGINT NOT NULL,
  fingerprint TEXT NOT NULL,
  created_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
  PRIMARY KEY (source_instance, entity_type, source_id)
);

CREATE INDEX IF NOT EXISTS cutover_import_receipts_target_idx
  ON cutover_import_receipts (entity_type, target_id);
