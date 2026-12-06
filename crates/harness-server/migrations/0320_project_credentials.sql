CREATE TABLE project_credentials (
    id UUID PRIMARY KEY,
    owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name TEXT NOT NULL CHECK (name ~ '^[A-Za-z0-9_]{1,64}$'),
    kind TEXT NOT NULL CHECK (kind IN ('ssh', 'api')),
    config JSONB NOT NULL,
    nonce BYTEA NOT NULL,
    ciphertext BYTEA NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE(owner_id,name),
    UNIQUE(owner_id,id)
);
CREATE TABLE project_credential_grants (
    owner_id UUID NOT NULL,
    project_id UUID NOT NULL,
    credential_id UUID NOT NULL,
    PRIMARY KEY(project_id,credential_id),
    FOREIGN KEY(owner_id,project_id) REFERENCES projects(owner_id,id) ON DELETE CASCADE,
    FOREIGN KEY(owner_id,credential_id) REFERENCES project_credentials(owner_id,id) ON DELETE CASCADE
);
ALTER TABLE project_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE project_credentials FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON project_credentials
    USING (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid);
ALTER TABLE project_credential_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE project_credential_grants FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON project_credential_grants
    USING (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid);
