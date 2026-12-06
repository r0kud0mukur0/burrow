-- Burrow phones: an Android phone (run by burrow-phoned on the phones VM) that
-- holds the official WhatsApp app for an account's dedicated number. Burrow
-- links to that number as a linked device. The phone sleeps when idle and is
-- woken about weekly so WhatsApp keeps the linked device.
CREATE TABLE whatsapp_phones (
    owner_id      UUID PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    created_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_used_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    last_woken_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

ALTER TABLE whatsapp_phones ENABLE ROW LEVEL SECURITY;
ALTER TABLE whatsapp_phones FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON whatsapp_phones
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);
CREATE POLICY system_maintenance ON whatsapp_phones
    USING (current_setting('harness.system', true) = 'on')
    WITH CHECK (current_setting('harness.system', true) = 'on');
