ALTER TABLE devices DROP CONSTRAINT devices_platform_check;
ALTER TABLE devices DROP CONSTRAINT devices_token_check;
ALTER TABLE devices ADD CONSTRAINT devices_platform_check CHECK (platform IN ('ios', 'android'));
ALTER TABLE devices ADD CONSTRAINT devices_token_check CHECK (
    (platform = 'ios' AND token ~ '^[0-9a-f]{32,200}$') OR
    (platform = 'android' AND length(token) BETWEEN 32 AND 4096 AND token ~ '^[A-Za-z0-9_:\-]+$')
);
