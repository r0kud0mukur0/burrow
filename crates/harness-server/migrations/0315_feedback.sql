-- In-app feedback: a message about the app, optionally pointing at one
-- section of the page (web) or screen (iOS), with pictures attached.
--
-- The selected section is stored as plain data: a CSS selector, the element's
-- visible text, a sanitised outerHTML snippet (scripts and inline handlers
-- stripped; clients show it as escaped text, never as HTML) and its bounding
-- rect. Pictures are ids of the author's own image files (`files`), so they
-- reuse the normal upload storage.
--
-- RLS: authors read and write their own rows. Admin endpoints open a system
-- transaction (harness.system = 'on') to read every row and to set status and
-- admin_note; the API checks the admin role before doing so.

CREATE TABLE feedback (
    id               UUID PRIMARY KEY,
    owner_id         UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
    message          TEXT NOT NULL CHECK (length(message) BETWEEN 1 AND 8000),
    page             TEXT NOT NULL DEFAULT '' CHECK (length(page) <= 2000),
    client           TEXT NOT NULL CHECK (client IN ('web', 'ios', 'cli')),
    app_version      TEXT NOT NULL DEFAULT '' CHECK (length(app_version) <= 100),
    viewport         JSONB,
    section_selector TEXT CHECK (length(section_selector) <= 1000),
    section_text     TEXT CHECK (length(section_text) <= 2000),
    section_html     TEXT CHECK (length(section_html) <= 4000),
    section_rect     JSONB,
    image_ids        UUID[] NOT NULL DEFAULT '{}' CHECK (cardinality(image_ids) <= 6),
    status           TEXT NOT NULL DEFAULT 'new' CHECK (status IN ('new', 'seen', 'resolved')),
    admin_note       TEXT NOT NULL DEFAULT '' CHECK (length(admin_note) <= 4000)
);

CREATE INDEX feedback_owner ON feedback (owner_id, created_at DESC);
CREATE INDEX feedback_status ON feedback (status, created_at DESC);

ALTER TABLE feedback ENABLE ROW LEVEL SECURITY;
ALTER TABLE feedback FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON feedback
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);
CREATE POLICY system_maintenance ON feedback
    USING (current_setting('harness.system', true) = 'on')
    WITH CHECK (current_setting('harness.system', true) = 'on');
