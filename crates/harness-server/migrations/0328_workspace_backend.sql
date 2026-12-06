ALTER TABLE user_sandboxes ADD COLUMN IF NOT EXISTS backend text NOT NULL DEFAULT 'proxmox'
    CHECK (backend IN ('proxmox', 'openshell'));
CREATE SEQUENCE IF NOT EXISTS openshell_workspace_id START 1000000 MAXVALUE 2147483647;
