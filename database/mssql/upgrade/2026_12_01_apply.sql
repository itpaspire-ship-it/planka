/*
  STEP 1 of 5 - APPLY: everything additive for an EXISTING MSSQL database created
  before the upstream sync (plankanban/planka master, merged into mssql-2026.12).

  One self-contained file: it creates the new table, adds the new columns and defaults,
  then adds the new indexes and primary key. Nothing is removed, and both the old and the
  new app build keep working after it runs, so it can be applied ahead of the deployment.
  Safe to run more than once.

  Run order on an existing database:
    1. upgrade/2026_12_01_apply.sql                  (this file)
    2. deploy the mssql-2026.12 build
    3. upgrade/2026_12_02_deactivate_sso_users.sql   (data: deactivate SSO accounts)
    4. upgrade/2026_12_03_delete_identity_links.sql  (data: delete provider links)
    5. upgrade/2026_12_04_drop_sso.sql               (objects: drop the SSO column and table)
  Take a backup before step 3. Each step is one transaction and safe to repeat, so if one
  fails you fix the cause and run that file again; steps already done need no redoing.
  Steps 3 and 4 are independent of each other, but both come before step 5.

  Fresh databases do not need any of these: ddl/*.sql already creates everything in its
  final shape. This file repeats the relevant statements from ddl/002, ddl/003 and ddl/004
  (the trusted_device table, its index and key, and the two webhook indexes) so that an
  upgrade is a single file. Keep it in step with those if they change.

  MSSQL equivalents of the upstream knex migrations:
    20260807130000_add_two_factor_authentication
    20260808120000_add_auto_logout_preference
    20260827130000_add_totp_attempt_limit
    20260917000000_add_scope_columns_to_webhook
    20260918000000_add_show_card_counter_to_boards
  (20260807120000_remove_single_sign_on_support is split across steps 3, 4 and 5.)
*/

/* ---- new table: trusted_device (two-factor "remember this device") ------- */

IF OBJECT_ID(N'planka.[trusted_device]', N'U') IS NULL
BEGIN
  CREATE TABLE planka.[trusted_device] (
    id BIGINT NOT NULL CONSTRAINT DF_trusted_device_id DEFAULT (NEXT VALUE FOR planka.next_id_seq),
    user_id BIGINT NOT NULL,
    token_hash NVARCHAR(MAX) NOT NULL,
    user_agent_summary NVARCHAR(MAX) NULL,
    browser_name NVARCHAR(MAX) NULL,
    browser_version NVARCHAR(MAX) NULL,
    os_name NVARCHAR(MAX) NULL,
    os_version NVARCHAR(MAX) NULL,
    device_type NVARCHAR(MAX) NULL,
    device_vendor NVARCHAR(MAX) NULL,
    device_model NVARCHAR(MAX) NULL,
    [label] NVARCHAR(MAX) NULL,
    expires_at DATETIME2(3) NOT NULL,
    last_used_at DATETIME2(3) NULL,
    created_at DATETIME2(3) NULL,
    updated_at DATETIME2(3) NULL
  );
END;
GO

/* ---- bridge for step 5: let both builds create users until is_sso_user is dropped -- */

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

/* ---- new indexes and key (columns above must exist first) -------------------- */

IF NOT EXISTS (
  SELECT 1 FROM sys.indexes
  WHERE name = 'IX_trusted_device_user_id_expires_at'
    AND object_id = OBJECT_ID(N'planka.[trusted_device]')
)
BEGIN
  CREATE INDEX IX_trusted_device_user_id_expires_at ON planka.[trusted_device] (user_id, expires_at);
END;
GO

IF NOT EXISTS (
  SELECT 1 FROM sys.indexes
  WHERE name = 'IX_webhook_project_id'
    AND object_id = OBJECT_ID(N'planka.[webhook]')
)
BEGIN
  CREATE INDEX IX_webhook_project_id ON planka.[webhook] (project_id);
END;
GO

IF NOT EXISTS (
  SELECT 1 FROM sys.indexes
  WHERE name = 'IX_webhook_user_id'
    AND object_id = OBJECT_ID(N'planka.[webhook]')
)
BEGIN
  CREATE INDEX IX_webhook_user_id ON planka.[webhook] (user_id);
END;
GO

IF NOT EXISTS (SELECT 1 FROM sys.key_constraints WHERE name = 'PK_trusted_device' AND parent_object_id = OBJECT_ID(N'planka.[trusted_device]'))
BEGIN
  ALTER TABLE planka.[trusted_device] ADD CONSTRAINT PK_trusted_device PRIMARY KEY (id);
END;
GO
