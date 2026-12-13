@echo off
setlocal EnableExtensions

rem ======================================================================
rem  Upgrade an EXISTING MSSQL database to the mssql-2026.12 schema.
rem
rem    run_upgrade.cmd            steps 1-4: additive, safe to run ahead of the deployment
rem    run_upgrade.cmd remove     step 6: DESTRUCTIVE, drops the SSO column and table
rem
rem  Needs sqlcmd (https://learn.microsoft.com/sql/tools/sqlcmd/sqlcmd-utility).
rem  Take a backup first. See 001_add_columns_2026_12.sql for the full run order.
rem
rem  Edit the settings below, then run this file from a Command Prompt.
rem  For a SQL login, put the password in the SQLCMDPASSWORD environment
rem  variable for this window (set SQLCMDPASSWORD=...) so it is not stored in a file.
rem ======================================================================

set "SERVER=localhost"
set "DATABASE=planka"

rem Leave SQL_USER empty to sign in with your Windows account.
set "SQL_USER="

rem -C trusts the server certificate (typical for a local or self-signed SQL Server).
rem Clear it if your server has a certificate your machine already trusts.
set "SQLCMD_EXTRA=-C"

rem ----------------------------------------------------------------------

set "MODE=%~1"
if "%MODE%"=="" set "MODE=add"
if /i not "%MODE%"=="add" if /i not "%MODE%"=="remove" (
  echo Unknown option "%MODE%". Use no option, or "remove".
  exit /b 2
)

where sqlcmd >nul 2>&1
if errorlevel 1 (
  echo sqlcmd was not found on PATH. Install it, then run this file again.
  exit /b 1
)

set "DIR=%~dp0"
set "DDL=%DIR%..\ddl"

if "%SQL_USER%"=="" (
  set "AUTH=-E"
) else (
  set "AUTH=-U "%SQL_USER%""
)

echo Server:   %SERVER%
echo Database: %DATABASE%
echo Mode:     %MODE%

if /i "%MODE%"=="remove" goto :remove

rem ---- Steps 1-4: additive -------------------------------------------------
call :run "%DDL%\002_tables_core.sql" || goto :failed
call :run "%DIR%001_add_columns_2026_12.sql" || goto :failed
call :run "%DDL%\003_indexes.sql" || goto :failed
call :run "%DDL%\004_constraints.sql" || goto :failed

echo.
echo Additive upgrade finished.
echo Next: deploy the mssql-2026.12 build, then run "run_upgrade.cmd remove".
exit /b 0

rem ---- Step 6: destructive -------------------------------------------------
:remove
echo.
echo This drops user_account.is_sso_user and the identity_provider_user table,
echo and deactivates accounts that were created through single sign-on.
echo It cannot be undone. Make sure you have a backup and that the
echo mssql-2026.12 build is already deployed.
echo.
set "CONFIRM="
set /p "CONFIRM=Type REMOVE to continue, anything else to stop: "
if /i not "%CONFIRM%"=="REMOVE" (
  echo Stopped. Nothing was changed.
  exit /b 1
)

call :run "%DIR%002_remove_sso_2026_12.sql" || goto :failed

echo.
echo Removal finished.
exit /b 0

:run
echo.
echo ==^> %~nx1
sqlcmd -S "%SERVER%" -d "%DATABASE%" %AUTH% %SQLCMD_EXTRA% -b -I -i "%~1"
exit /b %errorlevel%

:failed
echo.
echo FAILED. Stopped at the step above. Later steps were not run.
exit /b 1
