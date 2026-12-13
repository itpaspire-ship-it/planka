/*
  STEP 1 of 2 - additive changes for EXISTING MSSQL databases created before the
  upstream sync (plankanban/planka master, merged into mssql-2026.12).

  This file only ADDS columns and one default. It removes nothing, and both the old and
  the new app build keep working after it runs, so it can be applied ahead of the deployment.
  The destructive half is a separate file: 002_remove_sso_2026_12.sql.

  Fresh databases do not need either file: ddl/002_tables_core.sql already creates
  everything in its final shape. The ddl scripts only create what is missing and
  never alter an existing table, so this script adds the columns they cannot.

  Run order on an existing database (run_upgrade.cmd does this for you):
    1. ddl/002_tables_core.sql                 (creates the new trusted_device table)
    2. upgrade/001_add_columns_2026_12.sql     (this file)
    3. ddl/003_indexes.sql                     (new webhook / trusted_device indexes)
    4. ddl/004_constraints.sql                 (trusted_device primary key)
    5. deploy the mssql-2026.12 build
    6. upgrade/002_remove_sso_2026_12.sql      (drops the SSO column and table)

  Safe to run more than once.

  MSSQL equivalents of the upstream knex migrations:
    20260807130000_add_two_factor_authentication
    20260808120000_add_auto_logout_preference
    20260827130000_add_totp_attempt_limit
    20260917000000_add_scope_columns_to_webhook
    20260918000000_add_show_card_counter_to_boards
  (20260807120000_remove_single_sign_on_support is in 002_remove_sso_2026_12.sql)
*/

/* ---- bridge for 002: let both builds create users until is_sso_user is dropped -- */

-- is_sso_user is NOT NULL with no default, and the mssql-2026.12 build no longer writes it,
-- so with the column still in place every user insert would fail. A default lets the old
-- build (which still supplies a value) and the new build (which does not) both work.
-- Dynamic SQL so this batch compiles whether or not the column still exists.
IF COL_LENGTH(N'planka.user_account', N'is_sso_user') IS NOT NULL
  AND NOT EXISTS (
    SELECT 1
    FROM sys.default_constraints AS dc
    INNER JOIN sys.columns AS c
      ON c.object_id = dc.parent_object_id AND c.column_id = dc.parent_column_id
    WHERE dc.parent_object_id = OBJECT_ID(N'planka.user_account') AND c.name = N'is_sso_user'
  )
BEGIN
  EXEC (N'ALTER TABLE planka.[user_account]
            ADD CONSTRAINT DF_user_account_is_sso_user DEFAULT (0) FOR is_sso_user');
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
