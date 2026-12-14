/*
  STEP 5 of 5 - DROP: removes the single sign-on column and table from an EXISTING MSSQL
  database. DESTRUCTIVE and permanent. Objects only; the data changes are steps 3 and 4.

  MSSQL equivalent of the schema half of the upstream knex migration
    20260807120000_remove_single_sign_on_support

  What it does
    - drops the default on user_account.is_sso_user (added by step 1), then the column
    - drops the identity_provider_user table

  Before you run it
    - TAKE A BACKUP. Nothing here can be undone.
    - Deploy the mssql-2026.12 build first. The old build still reads and writes
      is_sso_user, so dropping the column under it breaks sign-in and user creation.
    - Run 2026_12_02_deactivate_sso_users.sql first. This script stops if it finds a single
      sign-on account that is still active, which means that step has not been run.

  Resuming
    One transaction: if it fails, nothing was dropped. Fix the cause and run it again.
    Safe to repeat: each drop checks that there is still something to remove.
*/

SET XACT_ABORT ON;

-- Refuse to drop the flag while accounts that depend on it are still active. Evaluated as
-- dynamic SQL so this batch compiles after the column is gone.
DECLARE @active_sso_accounts INT = 0;

IF COL_LENGTH(N'planka.user_account', N'is_sso_user') IS NOT NULL
BEGIN
  EXEC sp_executesql
    N'SELECT @count = COUNT(*) FROM planka.[user_account]
      WHERE is_sso_user = 1 AND is_deactivated = 0;',
    N'@count INT OUTPUT',
    @count = @active_sso_accounts OUTPUT;
END;

IF @active_sso_accounts > 0
BEGIN
  THROW 50001, N'Single sign-on accounts are still active. Run 2026_12_02_deactivate_sso_users.sql first.', 1;
END;

BEGIN TRANSACTION;

IF COL_LENGTH(N'planka.user_account', N'is_sso_user') IS NOT NULL
BEGIN
  -- A column cannot be dropped while a default constraint still depends on it, so remove
  -- whatever default is there first.
  DECLARE @default_constraint SYSNAME;

  SELECT @default_constraint = dc.name
  FROM sys.default_constraints AS dc
  INNER JOIN sys.columns AS c
    ON c.object_id = dc.parent_object_id AND c.column_id = dc.parent_column_id
  WHERE dc.parent_object_id = OBJECT_ID(N'planka.user_account') AND c.name = N'is_sso_user';

  IF @default_constraint IS NOT NULL
  BEGIN
    EXEC (N'ALTER TABLE planka.[user_account] DROP CONSTRAINT ' + QUOTENAME(@default_constraint));
  END;

  ALTER TABLE planka.[user_account] DROP COLUMN is_sso_user;
END;

IF OBJECT_ID(N'planka.[identity_provider_user]', N'U') IS NOT NULL
BEGIN
  DROP TABLE planka.[identity_provider_user];
END;

COMMIT TRANSACTION;
GO
