-- WhatsApp channel: each account links its own WhatsApp number as a companion
-- device (WhatsApp's linked-device protocol, like WhatsApp Web).
--
-- whatsapp_accounts: one row per Burrow account that has started linking.
--   session_nonce / session_ct hold the sealed device and Signal session state
--   (XChaCha20-Poly1305 under the server's secrets key, bound to the owner).
--   They are credentials: never returned by the API and never logged.
-- whatsapp_owner_numbers: the owner's personal numbers. Only verified numbers
--   are ever treated as instructions; a pending number may only answer its code.
-- whatsapp_messages: WhatsApp message id -> conversation, so a quoted reply to
--   a Burrow message continues the chat it came from.
--
-- RLS: owners read and write their own rows. The connection manager lists the
-- linked accounts at boot in a system transaction (harness.system = 'on').

CREATE TABLE whatsapp_accounts (
    owner_id          UUID PRIMARY KEY REFERENCES users (id) ON DELETE CASCADE,
    status            TEXT NOT NULL DEFAULT 'unlinked'
                      CHECK (status IN ('unlinked', 'pairing', 'connected', 'disconnected', 'logged_out')),
    linked_number     TEXT CHECK (linked_number ~ '^[0-9]{6,15}$'),
    session_nonce     BYTEA,
    session_ct        BYTEA,
    session_saved_at  TIMESTAMPTZ,
    notify            BOOLEAN NOT NULL DEFAULT true,
    notify_kinds      JSONB NOT NULL DEFAULT '{}'::jsonb,
    send_replies      BOOLEAN NOT NULL DEFAULT true,
    current_conversation_id UUID REFERENCES conversations (id) ON DELETE SET NULL,
    last_list         UUID[] NOT NULL DEFAULT '{}',
    last_error        TEXT CHECK (length(last_error) <= 500),
    linked_at         TIMESTAMPTZ,
    last_connected_at TIMESTAMPTZ,
    created_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    CHECK ((session_nonce IS NULL) = (session_ct IS NULL))
);

CREATE TABLE whatsapp_owner_numbers (
    id              UUID PRIMARY KEY,
    owner_id        UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    number          TEXT NOT NULL CHECK (number ~ '^[0-9]{6,15}$'),
    verified_at     TIMESTAMPTZ,
    code_hash       BYTEA,
    code_expires_at TIMESTAMPTZ,
    attempts        INT NOT NULL DEFAULT 0,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (owner_id, number)
);

CREATE TABLE whatsapp_messages (
    owner_id        UUID NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    wa_message_id   TEXT NOT NULL CHECK (length(wa_message_id) BETWEEN 1 AND 128),
    conversation_id UUID NOT NULL REFERENCES conversations (id) ON DELETE CASCADE,
    created_at      TIMESTAMPTZ NOT NULL DEFAULT now(),
    PRIMARY KEY (owner_id, wa_message_id)
);

CREATE INDEX whatsapp_messages_age ON whatsapp_messages (owner_id, created_at);

ALTER TABLE whatsapp_accounts ENABLE ROW LEVEL SECURITY;
ALTER TABLE whatsapp_accounts FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON whatsapp_accounts
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);
CREATE POLICY system_maintenance ON whatsapp_accounts
    USING (current_setting('harness.system', true) = 'on')
    WITH CHECK (current_setting('harness.system', true) = 'on');

ALTER TABLE whatsapp_owner_numbers ENABLE ROW LEVEL SECURITY;
ALTER TABLE whatsapp_owner_numbers FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON whatsapp_owner_numbers
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);

ALTER TABLE whatsapp_messages ENABLE ROW LEVEL SECURITY;
ALTER TABLE whatsapp_messages FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON whatsapp_messages
    USING (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid)
    WITH CHECK (owner_id = nullif(current_setting('harness.user_id', true), '')::uuid);
