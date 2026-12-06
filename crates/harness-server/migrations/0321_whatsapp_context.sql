ALTER TABLE whatsapp_messages ALTER COLUMN conversation_id DROP NOT NULL;
ALTER TABLE whatsapp_messages ADD COLUMN body TEXT NOT NULL DEFAULT '';
