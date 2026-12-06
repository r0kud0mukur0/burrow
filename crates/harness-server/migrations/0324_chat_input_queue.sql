CREATE TABLE chat_input_queue (
    id UUID PRIMARY KEY,
    owner_id UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    conversation_id UUID NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    content TEXT NOT NULL CHECK (length(content) BETWEEN 1 AND 200000),
    attachments JSONB NOT NULL DEFAULT '[]',
    idempotency_key TEXT,
    status TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','read','cancelled')),
    user_message_id UUID REFERENCES messages(id) ON DELETE SET NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE(owner_id,idempotency_key)
);
CREATE INDEX chat_input_queue_pending ON chat_input_queue(conversation_id,created_at,id) WHERE status='pending';
ALTER TABLE chat_input_queue ENABLE ROW LEVEL SECURITY;
ALTER TABLE chat_input_queue FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON chat_input_queue
    USING (owner_id=nullif(current_setting('harness.user_id',true),'')::uuid)
    WITH CHECK (owner_id=nullif(current_setting('harness.user_id',true),'')::uuid);
