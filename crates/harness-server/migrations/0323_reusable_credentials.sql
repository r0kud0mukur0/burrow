ALTER TABLE project_credentials DROP CONSTRAINT project_credentials_kind_check;
ALTER TABLE project_credentials ADD CHECK (kind IN ('ssh','ssh_password','website','api'));
-- Destinations belong to a use, not to a credential. Preserve SSH usernames.
CREATE TABLE project_ssh_hosts (
    owner_id UUID NOT NULL,
    project_id UUID NOT NULL,
    host TEXT NOT NULL,
    port INTEGER NOT NULL CHECK (port BETWEEN 1 AND 65535),
    known_hosts TEXT NOT NULL,
    PRIMARY KEY(project_id,host,port),
    FOREIGN KEY(owner_id,project_id) REFERENCES projects(owner_id,id) ON DELETE CASCADE
);
-- Preserve previously trusted server identities independently of credentials.
-- The migration holds these DDL locks until commit; no session sees RLS disabled.
ALTER TABLE project_credentials DISABLE ROW LEVEL SECURITY;
ALTER TABLE project_credential_grants DISABLE ROW LEVEL SECURITY;
INSERT INTO project_ssh_hosts(owner_id,project_id,host,port,known_hosts)
SELECT c.owner_id,g.project_id,c.config->>'host',coalesce((c.config->>'port')::integer,22),
       string_agg(DISTINCT 'burrow-target '||(c.config->>'host_key')||chr(10),'')
FROM project_credentials c JOIN project_credential_grants g ON g.credential_id=c.id
WHERE c.kind='ssh' AND c.config ? 'host' AND c.config ? 'host_key'
GROUP BY c.owner_id,g.project_id,c.config->>'host',coalesce((c.config->>'port')::integer,22);
UPDATE project_credentials SET config = CASE WHEN kind='ssh' THEN jsonb_build_object('username',coalesce(config->>'username',config->>'user','')) ELSE '{}'::jsonb END;
ALTER TABLE project_credentials ENABLE ROW LEVEL SECURITY;
ALTER TABLE project_credential_grants ENABLE ROW LEVEL SECURITY;
ALTER TABLE project_ssh_hosts ENABLE ROW LEVEL SECURITY;
ALTER TABLE project_ssh_hosts FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON project_ssh_hosts
    USING (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid);
