ALTER TABLE approvals ADD COLUMN answer TEXT;
ALTER TABLE approvals DROP CONSTRAINT approvals_decision_check;
ALTER TABLE approvals ADD CONSTRAINT approvals_decision_check
    CHECK (decision IN ('approved', 'denied', 'cancelled', 'expired', 'answered', 'skipped'));
ALTER TABLE whatsapp_messages ADD COLUMN question_id UUID;
