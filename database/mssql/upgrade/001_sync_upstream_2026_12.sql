/*
  Upgrade for EXISTING MSSQL databases created before the upstream sync
  (plankanban/planka master, merged into mssql-2026.12).

  Fresh databases do not need this: ddl/002_tables_core.sql already creates
  everything in its final shape. The ddl scripts only create what is missing and
  never alter an existing table, so this script adds the columns they cannot.

  Run order on an existing database:
    1. ddl/002_tables_core.sql   (creates the new trusted_device table)
    2. upgrade/001_sync_upstream_2026_12.sql   (this file: alters existing tables)
    3. ddl/003_indexes.sql       (new webhook / trusted_device indexes)
    4. ddl/004_constraints.sql   (trusted_device primary key)

  Safe to run more than once. Take a backup first: it drops the SSO column and table.

  These are the MSSQL equivalents of the upstream knex migrations:
    20260807120000_remove_single_sign_on_support
    20260807130000_add_two_factor_authentication
    20260808120000_add_auto_logout_preference
    20260827130000_add_totp_attempt_limit
    20260917000000_add_scope_columns_to_webhook
    20260918000000_add_show_card_counter_to_boards
*/

/* ---- 20260807120000: single sign-on support removed -------------------- */

-- Accounts provisioned through an identity provider have no local password, so they
-- are deactivated rather than silently left unusable. An admin can set a password and
-- reactivate them afterwards. Dynamic SQL because the column is dropped further down
-- and this batch must still compile once it is gone.
IF COL_LENGTH(N'planka.user_account', N'is_sso_user') IS NOT NULL
BEGIN
  EXEC (N'UPDATE planka.[user_account] SET is_deactivated = 1 WHERE is_sso_user = 1');
  ALTER TABLE planka.[user_account] DROP COLUMN is_sso_user;
END;
GO

IF OBJECT_ID(N'planka.[identity_provider_user]', N'U') IS NOT NULL
BEGIN
  DROP TABLE planka.[identity_provider_user];
END;
GO

/* ---- 20260807130000 / 20260808120000: two-factor auth + auto-logout ---- */

IF COL_LENGTH(N'planka.user_account', N'auto_logout_mode') IS NULL
BEGIN
  ALTER TABLE planka.[user_account]
    ADD auto_logout_mode NVARCHAR(255) NOT NULL
      CONSTRAINT DF_user_account_auto_logout_mode DEFAULT (N'30m');
END;
GO

IF COL_LENGTH(N'planka.user_account', N'totp_secret') IS NULL
BEGIN
  ALTER TABLE planka.[user_account] ADD totp_secret NVARCHAR(MAX) NULL;
END;
GO

IF COL_LENGTH(N'planka.user_account', N'is_totp_enabled') IS NULL
BEGIN
  ALTER TABLE planka.[user_account]
    ADD is_totp_enabled BIT NOT NULL
      CONSTRAINT DF_user_account_is_totp_enabled DEFAULT (0);
END;
GO

IF COL_LENGTH(N'planka.user_account', N'totp_enabled_at') IS NULL
BEGIN
  ALTER TABLE planka.[user_account] ADD totp_enabled_at DATETIME2(3) NULL;
END;
GO

-- jsonb upstream; the adapter stores JSON as text, like the other json columns here
IF COL_LENGTH(N'planka.user_account', N'totp_recovery_codes') IS NULL
BEGIN
  ALTER TABLE planka.[user_account] ADD totp_recovery_codes NVARCHAR(MAX) NULL;
END;
GO

/* ---- 20260827130000: wrong-code counter for a half-finished login ----- */

-- The default belongs on the column: sessions are also created by raw inserts
-- that never pass through the model.
IF COL_LENGTH(N'planka.session', N'pending_token_attempts') IS NULL
BEGIN
  ALTER TABLE planka.[session]
    ADD pending_token_attempts INT NOT NULL
      CONSTRAINT DF_session_pending_token_attempts DEFAULT (0);
END;
GO

/* ---- 20260917000000: optional project / acting-user scope on webhooks -- */

IF COL_LENGTH(N'planka.webhook', N'project_id') IS NULL
BEGIN
  ALTER TABLE planka.[webhook] ADD project_id BIGINT NULL;
END;
GO

IF COL_LENGTH(N'planka.webhook', N'user_id') IS NULL
BEGIN
  ALTER TABLE planka.[webhook] ADD user_id BIGINT NULL;
END;
GO

/* ---- 20260918000000: list card counter on boards ----------------------- */

IF COL_LENGTH(N'planka.board', N'show_card_counter') IS NULL
BEGIN
  ALTER TABLE planka.[board]
    ADD show_card_counter BIT NOT NULL
      CONSTRAINT DF_board_show_card_counter DEFAULT (0);
END;
GO
