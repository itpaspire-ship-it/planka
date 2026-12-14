/*
  STEP 3 of 5 - DEACTIVATE: data change 1 of 2 for the single sign-on removal, on an
  EXISTING MSSQL database. Rows only; nothing is dropped.

  MSSQL equivalent of the data half of the upstream knex migration
    20260807120000_remove_single_sign_on_support

  What it does
    - deactivates every account that was provisioned through an identity provider

  Accounts that came from an identity provider have no local password, so they would
  silently become unusable once the flag is gone. They are deactivated instead, which makes
  their state visible in the administration UI: an admin can set a password and
  reactivate them afterwards.

  Before you run it
    - TAKE A BACKUP.
    - Deploy the mssql-2026.12 build first.

  Resuming
    One transaction: if it fails, nothing was changed. Fix the cause and run it again.
    Safe to repeat. Accounts already deactivated are left alone, and once is_sso_user has
    been dropped (step 5) it does nothing.
    It is independent of 2026_12_03_delete_identity_links.sql; run them in either order.
    It must run BEFORE 2026_12_04_drop_sso.sql, which needs the column to still be there.
*/

SET XACT_ABORT ON;

BEGIN TRANSACTION;

-- Dynamic SQL because the column no longer exists once step 5 has run, and this batch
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
END
ELSE
BEGIN
  PRINT N'user_account.is_sso_user is already gone. Nothing to deactivate.';
END;

COMMIT TRANSACTION;
GO
