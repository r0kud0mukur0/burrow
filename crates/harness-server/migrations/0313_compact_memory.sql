-- Auto-compact: each user picks when a long chat is summarised, and details
-- the summary drops but that matter later are kept as memories, scoped to the
-- chat's project (NULL = everywhere).
ALTER TABLE learning_settings
    ADD COLUMN compact_at REAL CHECK (compact_at IS NULL OR (compact_at >= 0.3 AND compact_at <= 0.95)),
    ADD COLUMN compact_memories BOOLEAN NOT NULL DEFAULT TRUE;

ALTER TABLE memory_entries ADD COLUMN project_id UUID REFERENCES projects (id) ON DELETE CASCADE;
CREATE INDEX memory_entries_project ON memory_entries (project_id) WHERE project_id IS NOT NULL;

ALTER TABLE memory_entries DROP CONSTRAINT IF EXISTS memory_entries_origin_check;
ALTER TABLE memory_entries ADD CONSTRAINT memory_entries_origin_check
    CHECK (origin IN ('user', 'agent', 'review', 'import', 'curator', 'compact'));
