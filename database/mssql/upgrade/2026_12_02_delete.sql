/*
  STEP 3 of 4 - DELETE: the data changes of the single sign-on removal, on an EXISTING
  MSSQL database. Rows only; no table or column is dropped here (that is step 4).

  MSSQL equivalent of the data half of the upstream knex migration
    20260807120000_remove_single_sign_on_support

  What it does
    - deactivates every account that was provisioned through an identity provider
    - deletes the identity-provider links (identity_provider_user rows)

  Accounts that came from an identity provider have no local password, so they would
  silently become unusable once the flag is gone. They are deactivated instead, which makes
  their state visible in the administration UI: an admin can set a password and
  reactivate them afterwards.

  Before you run it
    - TAKE A BACKUP. The deleted links cannot be recovered afterwards.
    - Deploy the mssql-2026.12 build first.

  Runs as one transaction: either both changes are made or neither is. Safe to run more
  than once; once the SSO objects are gone it does nothing.
*/

SET XACT_ABORT ON;

BEGIN TRANSACTION;

-- Dynamic SQL because the column no longer exists once step 4 has run, and this batch
-- must still compile then.
IF COL_LENGTH(N'planka.user_account', N'is_sso_user') IS NOT NULL
BEGIN
  DECLARE @deactivated INT;

  EXEC sp_executesql
    N'UPDATE planka.[user_account] SET is_deactivated = 1
      WHERE is_sso_user = 1 AND is_deactivated = 0;
      SET @count = @@ROWCOUNT;',
    N'@count INT OUTPUT',
    @count = @deactivated OUTPUT;

  PRINT CONCAT(N'Deactivated ', @deactivated, N' single sign-on account(s).');
END;

IF OBJECT_ID(N'planka.[identity_provider_user]', N'U') IS NOT NULL
BEGIN
  DECLARE @deleted INT;

  DELETE FROM planka.[identity_provider_user];
  SET @deleted = @@ROWCOUNT;

  PRINT CONCAT(N'Deleted ', @deleted, N' identity-provider link(s).');
END;

COMMIT TRANSACTION;
GO
