CREATE TABLE tool_approval_preferences (
    owner_id UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    mode TEXT NOT NULL DEFAULT 'manual' CHECK (mode IN ('manual', 'auto'))
);
ALTER TABLE tool_approval_preferences ENABLE ROW LEVEL SECURITY;
ALTER TABLE tool_approval_preferences FORCE ROW LEVEL SECURITY;
CREATE POLICY owner_only ON tool_approval_preferences
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);
