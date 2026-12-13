/*
  STEP 2 of 2 - DESTRUCTIVE: removes single sign-on from an EXISTING MSSQL database.

  MSSQL equivalent of the upstream knex migration
    20260807120000_remove_single_sign_on_support

  What it does
    - deactivates every account that was provisioned through an identity provider
    - drops user_account.is_sso_user
    - drops the identity_provider_user table (the provider links are gone for good)

  Before you run it
    - TAKE A BACKUP. Nothing here can be undone, including the data in the dropped table.
    - Deploy the mssql-2026.12 build first. The old build still reads and writes
      is_sso_user, so dropping the column under it breaks sign-in and user creation.
    - Run 001_add_columns_2026_12.sql first. It gives the column a default, which is what
      lets the new build create users until this script drops the column.

  Accounts that came from an identity provider have no local password, so they would
  silently become unusable once the flag is gone. They are deactivated instead, which makes
  their state visible in the administration UI: an admin can set a password and
  reactivate them afterwards.

  Safe to run more than once: each step checks that there is still something to remove.
*/

-- Dynamic SQL because the column is dropped in the same batch, which must still
-- compile after it is gone.
IF COL_LENGTH(N'planka.user_account', N'is_sso_user') IS NOT NULL
BEGIN
  EXEC (N'UPDATE planka.[user_account] SET is_deactivated = 1 WHERE is_sso_user = 1');

  -- A column cannot be dropped while a default constraint still depends on it
  -- (001_add_columns_2026_12.sql adds one), so remove whatever default is there first.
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
GO

IF OBJECT_ID(N'planka.[identity_provider_user]', N'U') IS NOT NULL
BEGIN
  DROP TABLE planka.[identity_provider_user];
END;
GO
