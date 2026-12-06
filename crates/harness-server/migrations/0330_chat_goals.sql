CREATE TABLE conversation_goals (
    conversation_id uuid PRIMARY KEY REFERENCES conversations(id) ON DELETE CASCADE,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    outcome text NOT NULL CHECK (length(outcome) BETWEEN 1 AND 12000),
    updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE conversation_goals ENABLE ROW LEVEL SECURITY;
ALTER TABLE conversation_goals FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON conversation_goals
 USING (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid)
 WITH CHECK (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid);
