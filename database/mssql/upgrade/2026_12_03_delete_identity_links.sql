/*
  STEP 4 of 5 - DELETE: data change 2 of 2 for the single sign-on removal, on an
  EXISTING MSSQL database. Rows only; the table itself is dropped in step 5.

  MSSQL equivalent of the data half of the upstream knex migration
    20260807120000_remove_single_sign_on_support

  What it does
    - deletes the identity-provider links (identity_provider_user rows)

  Before you run it
    - TAKE A BACKUP. The deleted links cannot be recovered afterwards.
    - Deploy the mssql-2026.12 build first.

  Resuming
    One transaction: if it fails, nothing was deleted. Fix the cause and run it again.
    Safe to repeat. Once the table has been dropped (step 5) it does nothing.
    It is independent of 2026_12_02_deactivate_sso_users.sql; run them in either order.
*/

SET XACT_ABORT ON;

BEGIN TRANSACTION;

IF OBJECT_ID(N'planka.[identity_provider_user]', N'U') IS NOT NULL
BEGIN
  DECLARE @deleted INT;

  DELETE FROM planka.[identity_provider_user];
  SET @deleted = @@ROWCOUNT;

  PRINT CONCAT(N'Deleted ', @deleted, N' identity-provider link(s).');
END
ELSE
BEGIN
  PRINT N'planka.identity_provider_user is already gone. Nothing to delete.';
END;

COMMIT TRANSACTION;
GO
