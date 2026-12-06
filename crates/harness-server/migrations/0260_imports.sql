-- Share to Burrow: imports of skills, MCP servers and connectors from a post.
-- Nothing here installs anything; staging goes through learning cards.
CREATE TABLE imports (
    id UUID PRIMARY KEY,
    owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    project_hint UUID REFERENCES projects(id) ON DELETE SET NULL,
    source_kind TEXT NOT NULL CHECK (source_kind IN ('url','text','media')),
    url TEXT,
    input_text TEXT NOT NULL DEFAULT '',
    media_ids UUID[] NOT NULL DEFAULT '{}',
    status TEXT NOT NULL DEFAULT 'queued' CHECK (status IN
        ('queued','fetching','decoding','extracting','resolving','scanning','recommending','ready','needs_input','failed')),
    stage_note TEXT NOT NULL DEFAULT '',
    decoded JSONB NOT NULL DEFAULT '{}',
    needs TEXT CHECK (needs IN ('screenshot','paste_text')),
    error TEXT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX imports_owner_recent ON imports(owner_id, created_at DESC);

CREATE TABLE import_candidates (
    id UUID PRIMARY KEY,
    import_id UUID NOT NULL REFERENCES imports(id) ON DELETE CASCADE,
    owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('skill','mcp','connector','repo','npm','pypi','unknown')),
    name TEXT NOT NULL,
    source JSONB NOT NULL DEFAULT '{}',
    evidence JSONB NOT NULL DEFAULT '{}',
    scan JSONB NOT NULL DEFAULT '{}',
    recommendation JSONB NOT NULL DEFAULT '{}',
    state TEXT NOT NULL DEFAULT 'found' CHECK (state IN ('found','unresolved','installed','staged','approved','rejected','dismissed')),
    card_id UUID REFERENCES learning_events(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX import_candidates_import ON import_candidates(import_id);

DO $$ DECLARE t TEXT; BEGIN
    FOREACH t IN ARRAY ARRAY['imports','import_candidates'] LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY',t);
        EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY',t);
        EXECUTE format('CREATE POLICY tenant_isolation ON %I USING (owner_id = nullif(current_setting(''harness.user_id'',true),'''')::uuid) WITH CHECK (owner_id = nullif(current_setting(''harness.user_id'',true),'''')::uuid)',t);
    END LOOP;
END $$;
-- Startup recovery marks imports interrupted by a restart as failed.
CREATE POLICY system_maintenance ON imports USING (current_setting('harness.system', true) = 'on');

-- An imported MCP server or connector is proposed as a learning card too.
ALTER TABLE learning_events DROP CONSTRAINT IF EXISTS learning_events_kind_check;
ALTER TABLE learning_events ADD CONSTRAINT learning_events_kind_check CHECK (kind IN ('memory', 'skill', 'mcp'));
