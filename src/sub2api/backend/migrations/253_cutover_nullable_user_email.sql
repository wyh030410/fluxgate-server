-- Isolated cutover support: email-less legacy users are not email-login or
-- recovery identities. Source receipts remain their only migration identity.
ALTER TABLE users ALTER COLUMN email DROP NOT NULL;
