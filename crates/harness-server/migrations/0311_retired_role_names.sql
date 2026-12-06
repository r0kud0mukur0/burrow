-- Names of roles the user renamed or deleted, so Settings can keep warning
-- about instructions that still use them (and nothing else that starts with @).
ALTER TABLE user_roles_seeded ADD COLUMN retired TEXT[] NOT NULL DEFAULT '{}';
