-- Skills grouped by the tool they are for (Stripe, Twilio, Django ...).
-- A group can be turned off everywhere and on for chosen projects; Burrow
-- copies that choice onto each member skill's project assignment
-- (integration_scopes), which chat skill selection already obeys.
-- When a project chat mentions a tool whose group is off there, Burrow
-- suggests turning it on for that project, once per project and group.

ALTER TABLE skills ADD COLUMN tool_group TEXT;
CREATE INDEX skills_tool_group ON skills (owner_id, tool_group) WHERE tool_group IS NOT NULL;

CREATE TABLE skill_groups (
    owner_id UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    key TEXT NOT NULL CHECK (key ~ '^[a-z0-9][a-z0-9-]{0,47}$'),
    name TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 80),
    keywords TEXT[] NOT NULL DEFAULT '{}',
    everywhere BOOLEAN NOT NULL DEFAULT true,
    project_ids UUID[] NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (owner_id, key),
    CHECK (cardinality(keywords) <= 40),
    CHECK ((everywhere AND cardinality(project_ids) = 0) OR (NOT everywhere AND cardinality(project_ids) <= 200))
);
ALTER TABLE skill_groups ENABLE ROW LEVEL SECURITY;
ALTER TABLE skill_groups FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON skill_groups
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);

CREATE TABLE skill_group_suggestions (
    id UUID PRIMARY KEY,
    owner_id UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    project_id UUID NOT NULL REFERENCES projects (id) ON DELETE CASCADE,
    tool_group TEXT NOT NULL,
    conversation_id UUID REFERENCES conversations (id) ON DELETE SET NULL,
    reason TEXT NOT NULL DEFAULT '',
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending', 'accepted', 'dismissed')),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    decided_at TIMESTAMPTZ,
    UNIQUE (owner_id, project_id, tool_group)
);
ALTER TABLE skill_group_suggestions ENABLE ROW LEVEL SECURITY;
ALTER TABLE skill_group_suggestions FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON skill_group_suggestions
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);

ALTER TABLE inbox_items DROP CONSTRAINT inbox_items_kind_check;
ALTER TABLE inbox_items ADD CONSTRAINT inbox_items_kind_check
    CHECK (kind IN ('job_result', 'job_failed', 'notice', 'ship_update', 'import_ready', 'skill_suggestion'));
