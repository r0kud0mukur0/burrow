-- An import that finished (ready to review) or needs the post's text sends a
-- notification. Tapping it opens that import, so the item carries its id.

ALTER TABLE inbox_items
    ADD COLUMN import_id UUID REFERENCES imports (id) ON DELETE SET NULL;

ALTER TABLE inbox_items DROP CONSTRAINT inbox_items_kind_check;
ALTER TABLE inbox_items ADD CONSTRAINT inbox_items_kind_check
    CHECK (kind IN ('job_result', 'job_failed', 'notice', 'ship_update', 'import_ready'));
