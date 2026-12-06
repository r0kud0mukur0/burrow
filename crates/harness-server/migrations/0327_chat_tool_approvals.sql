ALTER TABLE conversations ADD COLUMN tool_approval_mode TEXT
    CHECK (tool_approval_mode IN ('manual', 'auto'));
