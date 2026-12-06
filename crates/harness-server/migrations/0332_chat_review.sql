ALTER TABLE schedules ADD COLUMN chat_review boolean NOT NULL DEFAULT false;
CREATE TABLE conversation_reviews (
    conversation_id uuid PRIMARY KEY REFERENCES conversations(id) ON DELETE CASCADE,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    message_id uuid NOT NULL REFERENCES messages(id) ON DELETE CASCADE,
    run_id uuid NOT NULL REFERENCES runs(id) ON DELETE CASCADE,
    status text NOT NULL CHECK (status IN ('unfinished','complete','needs_owner')),
    reason text NOT NULL DEFAULT '',
    updated_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE conversation_reviews ENABLE ROW LEVEL SECURITY;
ALTER TABLE conversation_reviews FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON conversation_reviews
 USING (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid)
 WITH CHECK (owner_id = nullif(current_setting('harness.user_id',true),'')::uuid);
