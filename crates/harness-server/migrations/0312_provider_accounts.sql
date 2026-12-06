-- Extra subscription accounts (a second Claude, Codex or Kimi sign-in).
--
-- Every user has an implicit "main" account per provider: the CLI's usual
-- sign-in in their workspace. Each row here adds a named one whose sign-in
-- lives in its own folder in the workspace (CLAUDE_CONFIG_DIR, CODEX_HOME,
-- KIMI_CODE_HOME). Model ids name it as `claude.work:<model>`; without an
-- account, `claude:<model>` tries main and then each named account in order.
-- Only the label is stored; credentials never leave the workspace.

CREATE TABLE provider_accounts (
    owner_id   UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    provider   TEXT NOT NULL CHECK (provider IN ('claude', 'codex', 'kimi')),
    label      TEXT NOT NULL CHECK (label ~ '^[a-z][a-z0-9_]{0,19}$' AND label <> 'main'),
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (owner_id, provider, label)
);

ALTER TABLE provider_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE provider_accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON provider_accounts
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);
