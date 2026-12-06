-- Cloud API connections and user-defined roles.
--
-- A connection is one OpenAI-compatible service (OpenRouter, OpenAI, Anthropic,
-- Google, Groq, ...) with the user's own API key. The key is sealed with the
-- server's secrets key (XChaCha20-Poly1305, owner and connection id bound as
-- associated data) and is never returned by the API. `models` are the model ids
-- the user chose to keep; the picker shows them as `api:<slug>/<model>`.
--
-- A role is a name the user picks (advisor, critic, translator, ...) with a
-- one-line purpose, optional instructions and an ordered list of models: the
-- first answers, the rest are backups. Chats call roles through delegate_agent
-- or an @mention. Both tables are per-user and guarded by the same RLS policy
-- as the chat tables.

CREATE TABLE api_connections (
    id          UUID PRIMARY KEY,
    owner_id    UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    slug        TEXT NOT NULL CHECK (slug ~ '^[a-z0-9][a-z0-9-]{0,31}$'),
    name        TEXT NOT NULL CHECK (length(name) BETWEEN 1 AND 60),
    preset      TEXT NOT NULL DEFAULT 'custom',
    base_url    TEXT NOT NULL CHECK (base_url ~ '^https?://' AND length(base_url) <= 300),
    key_nonce   BYTEA NOT NULL,
    key_sealed  BYTEA NOT NULL,
    key_hint    TEXT NOT NULL DEFAULT '',
    models      TEXT[] NOT NULL DEFAULT '{}' CHECK (cardinality(models) <= 100),
    created_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (owner_id, slug)
);

CREATE TABLE user_roles (
    id           UUID PRIMARY KEY,
    owner_id     UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    name         TEXT NOT NULL CHECK (name ~ '^[a-z][a-z0-9_-]{0,31}$'),
    description  TEXT NOT NULL DEFAULT '' CHECK (length(description) <= 200),
    instructions TEXT NOT NULL DEFAULT '' CHECK (length(instructions) <= 4000),
    models       TEXT[] NOT NULL CHECK (cardinality(models) BETWEEN 1 AND 4),
    mode         TEXT NOT NULL DEFAULT 'consult' CHECK (mode IN ('consult', 'work')),
    position     INTEGER NOT NULL DEFAULT 0,
    created_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at   TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (owner_id, name)
);

-- Set once the starting roles were written for a user, so deleting them all
-- doesn't bring them back.
CREATE TABLE user_roles_seeded (
    owner_id   UUID PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

DO $$
DECLARE t TEXT;
BEGIN
    FOREACH t IN ARRAY ARRAY['api_connections', 'user_roles', 'user_roles_seeded'] LOOP
        EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
        EXECUTE format(
            'CREATE POLICY tenant_isolation ON %I USING (owner_id = nullif(current_setting(''harness.user_id'', true), '''')::uuid) '
            'WITH CHECK (owner_id = nullif(current_setting(''harness.user_id'', true), '''')::uuid)', t);
    END LOOP;
END $$;

-- The Review button's advisor list is the advisor role, which may hold four models.
ALTER TABLE advisor_settings DROP CONSTRAINT IF EXISTS advisor_settings_models_check;
ALTER TABLE advisor_settings ADD CONSTRAINT advisor_settings_models_check CHECK (cardinality(models) <= 4);
