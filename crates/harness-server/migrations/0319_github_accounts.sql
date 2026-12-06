-- Sign-ins live in the owner's sandbox. Only names and project assignments
-- are stored here; no GitHub token crosses the workspace control API.
CREATE TABLE github_accounts (
    id UUID PRIMARY KEY,
    owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    label TEXT NOT NULL CHECK (char_length(label) BETWEEN 1 AND 60),
    login TEXT,
    github_id BIGINT,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE(owner_id, id),
    UNIQUE(owner_id, label)
);
ALTER TABLE github_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE github_accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON github_accounts
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);

ALTER TABLE projects ADD COLUMN github_account_id UUID;
ALTER TABLE projects ADD COLUMN github_repository TEXT;
ALTER TABLE projects ADD CONSTRAINT project_github_repository_account
    CHECK (github_repository IS NULL OR github_account_id IS NOT NULL);
ALTER TABLE projects ADD CONSTRAINT project_github_account_fk
    FOREIGN KEY(owner_id, github_account_id) REFERENCES github_accounts(owner_id, id);
ALTER TABLE projects ADD CONSTRAINT project_github_sandbox_only
    CHECK (github_account_id IS NULL OR kind = 'sandbox');
