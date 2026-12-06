-- Each project's document set: "standard" (Burrow's small default set),
-- "custom" (a list the person writes) or "off". It is added only to that
-- project's chats. Existing projects start off; new projects take the
-- account's choice for new projects (off unless the person picks standard).
-- (0316 is reserved for WhatsApp.)

ALTER TABLE projects ADD COLUMN document_set JSONB NOT NULL DEFAULT '{"mode": "off"}'
    CHECK (jsonb_typeof(document_set) = 'object' AND document_set->>'mode' IN ('standard', 'custom', 'off'));

ALTER TABLE user_instructions ADD COLUMN new_project_documents TEXT NOT NULL DEFAULT 'off'
    CHECK (new_project_documents IN ('standard', 'off'));
