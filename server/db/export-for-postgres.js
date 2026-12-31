/* eslint-disable no-console */
// Tables and batches are read one after another on purpose
/* eslint-disable no-await-in-loop, no-restricted-syntax, no-continue */

/**
 * Exports the data in MSSQL as SQL files that load into the Postgres database of the original
 * Planka (v2.3.1). Only reads from MSSQL. See database/postgres/README.md.
 *
 * Usage: npm run db:export-for-postgres -- /absolute/path/to/empty-folder
 */

const fs = require('fs');
const path = require('path');
const { createRequire } = require('module');

const knexfile = require('./knexfile');
const { getDatabaseSchema } = require('../utils/database');

// The same driver the app uses. Knex picks up a much older `tedious` here, which crashes on connect
const sql = createRequire(require.resolve('machinepack-mssql'))('mssql');

const BATCH_SIZE = 500;

// Columns the original has on each table, besides `id`, `created_at` and `updated_at`.
// `session` and `trusted_device` are left out on purpose (users sign in again), and so are the
// migration tables (Postgres keeps its own).
const TABLES = {
  user_account: `email password role name username avatar phone organization language
    subscribe_to_own_cards subscribe_to_card_when_commenting turn_off_recent_card_highlighting
    enable_favorites_by_default default_editor_mode default_home_view default_projects_order
    is_deactivated password_changed_at terms_signature terms_accepted_at api_key_prefix
    api_key_hash api_key_created_at auto_logout_mode totp_secret is_totp_enabled totp_enabled_at
    totp_recovery_codes`,
  project: `owner_project_manager_id background_image_id name description background_type
    background_gradient is_hidden`,
  project_favorite: 'project_id user_id',
  project_manager: 'project_id user_id',
  background_image: 'project_id uploaded_file_id extension size',
  base_custom_field_group: 'project_id name',
  board: `project_id position name default_view default_card_type limit_card_types_to_default_one
    always_display_card_creator expand_task_lists_by_default display_card_ages show_card_counter`,
  board_subscription: 'board_id user_id',
  board_membership: 'project_id board_id user_id role can_comment',
  label: 'board_id position name color',
  list: 'board_id type position name color',
  card: `board_id list_id creator_user_id prev_list_id cover_attachment_id type position name
    description due_date stopwatch list_changed_at comments_total is_closed is_due_completed`,
  card_subscription: 'card_id user_id is_permanent',
  card_membership: 'card_id user_id',
  card_label: 'card_id label_id',
  task_list: 'card_id position name show_on_front_of_card hide_completed_tasks',
  task: 'task_list_id assignee_user_id position name is_completed linked_card_id',
  attachment: 'card_id creator_user_id type data name',
  custom_field_group: 'board_id card_id base_custom_field_group_id position name',
  custom_field: `base_custom_field_group_id custom_field_group_id position name
    show_on_front_of_card`,
  custom_field_value: 'card_id custom_field_group_id custom_field_id content',
  comment: 'card_id user_id text',
  action: 'card_id user_id type data board_id',
  notification: `user_id creator_user_id board_id card_id comment_id action_id type data
    is_read`,
  notification_service: 'user_id board_id url format',
  webhook: 'board_id name url access_token events excluded_events project_id user_id',
  config: `smtp_host smtp_port smtp_name smtp_secure smtp_tls_reject_unauthorized smtp_user
    smtp_password smtp_from`,
  internal_config: 'storage_limit active_users_limit is_initialized',
  storage_usage: 'total user_avatars background_images attachments',
  uploaded_file: 'references_total type mime_type size',
};

const SKIPPED_TABLES = ['session', 'trusted_device', 'migration', 'migration_lock'];

// The original's migrations already insert a row into these, so it is replaced
const SEEDED_TABLES = ['config', 'internal_config', 'storage_usage'];

// Columns that are text in MSSQL but have another type in Postgres
const JSON_COLUMNS = [
  'user_account.avatar',
  'user_account.totp_recovery_codes',
  'card.stopwatch',
  'action.data',
  'attachment.data',
  'notification.data',
];

const TEXT_ARRAY_COLUMNS = ['webhook.events', 'webhook.excluded_events'];

const getColumns = (table) => ['id', ...TABLES[table].split(/\s+/), 'created_at', 'updated_at'];

const quoteName = (name) => `"${name}"`;
const quoteText = (value) => `'${value.replace(/'/g, "''")}'`;
const quoteMssqlName = (name) => `[${name.replace(/]/g, ']]')}]`;

// Postgres rejects NUL characters, and a lone surrogate would be silently altered
const checkText = (value) => {
  if (value.includes('\0')) {
    throw new Error('contains a NUL character');
  }
  if (!value.isWellFormed()) {
    throw new Error('contains invalid Unicode');
  }
};

const checkJson = (value) => {
  if (typeof value === 'string') {
    checkText(value);
  } else if (value !== null && typeof value === 'object') {
    Object.entries(value).forEach(([key, item]) => {
      checkText(key);
      checkJson(item);
    });
  }
};

const toLiteral = (key, value) => {
  if (value === null) {
    return 'NULL';
  }
  if (typeof value === 'boolean') {
    return value ? 'TRUE' : 'FALSE';
  }
  if (typeof value === 'number') {
    return String(value);
  }

  checkText(value);

  if (JSON_COLUMNS.includes(key)) {
    checkJson(JSON.parse(value));
    return `${quoteText(value)}::jsonb`;
  }

  if (TEXT_ARRAY_COLUMNS.includes(key)) {
    const items = JSON.parse(value);

    if (!Array.isArray(items) || !items.every((item) => typeof item === 'string')) {
      throw new Error('is not a JSON list of text');
    }

    items.forEach(checkText);
    return `ARRAY[${items.map(quoteText).join(', ')}]::text[]`;
  }

  return quoteText(value);
};

// Dates and 64-bit numbers are read as text, so no time zone or precision can change them
const toSelectExpression = (column, type) => {
  const name = quoteMssqlName(column);

  if (type === 'datetime2') {
    return `CONVERT(VARCHAR(27), t.${name}, 121) AS ${name}`;
  }
  if (type === 'bigint') {
    return `CONVERT(VARCHAR(20), t.${name}) AS ${name}`;
  }

  return `t.${name}`;
};

const sqlFile = (statements) =>
  [
    '\\set ON_ERROR_STOP on',
    "SET client_encoding = 'UTF8';",
    'SET standard_conforming_strings = on;',
    ...statements,
    '',
  ].join('\n');

const buildCheckSql = () => {
  const expected = Object.keys(TABLES)
    .map((table) =>
      getColumns(table)
        .map((column) => `(${quoteText(table)}, ${quoteText(column)})`)
        .join(', '),
    )
    .join(',\n    ');

  return sqlFile([
    `DO $check$
DECLARE missing text;
BEGIN
  SELECT string_agg(e.t || '.' || e.c, ', ') INTO missing
  FROM (VALUES
    ${expected}
  ) AS e (t, c)
  WHERE NOT EXISTS (
    SELECT 1 FROM information_schema.columns i
    WHERE i.table_schema = current_schema() AND i.table_name = e.t AND i.column_name = e.c
  );
  IF missing IS NOT NULL THEN
    RAISE EXCEPTION 'The target database lacks: %', missing;
  END IF;
END
$check$;`,
  ]);
};

const buildVerifySql = (counts) => {
  const checks = Object.entries(counts)
    .filter(([table, count]) => count > 0 || !SEEDED_TABLES.includes(table))
    .map(
      ([table, count]) => `  IF (SELECT count(*) FROM ${quoteName(table)}) <> ${count} THEN
    RAISE EXCEPTION '${table}: expected ${count} rows';
  END IF;`,
    );

  return sqlFile([
    `DO $verify$\nBEGIN\n${checks.join('\n')}\nEND\n$verify$;`,
    "SELECT 'All row counts match' AS result;",
  ]);
};

const exportTable = async ({ query, schema, table, types, filePath, problems }) => {
  const columns = getColumns(table);
  const selectList = columns.map((column) => toSelectExpression(column, types[column])).join(', ');
  const from = `${quoteMssqlName(schema)}.${quoteMssqlName(table)}`;

  let file;
  let count = 0;
  let lastId = null;

  for (;;) {
    // Ordered by the table's own id, not by the text alias of the same name
    const rows = await query(
      `SELECT TOP (${BATCH_SIZE}) ${selectList} FROM ${from} AS t
      ${lastId === null ? '' : 'WHERE t.[id] > @lastId'} ORDER BY t.[id]`,
      lastId === null ? {} : { lastId },
    );

    if (rows.length === 0) {
      break;
    }

    const values = rows.map((row) => {
      const literals = columns.map((column) => {
        try {
          return toLiteral(`${table}.${column}`, row[column]);
        } catch (error) {
          problems.push(`${table} id ${row.id}, column ${column}: ${error.message}`);
          return 'NULL';
        }
      });

      return `(${literals.join(', ')})`;
    });

    if (file === undefined) {
      file = fs.openSync(filePath, 'w', 0o600);

      const header = ['BEGIN;'];
      if (SEEDED_TABLES.includes(table)) {
        header.push(`DELETE FROM ${quoteName(table)};`);
      }

      fs.writeSync(file, sqlFile(header));
    }

    fs.writeSync(
      file,
      `INSERT INTO ${quoteName(table)} (${columns.map(quoteName).join(', ')}) VALUES
${values.join(',\n')}
ON CONFLICT ("id") DO NOTHING;\n`,
    );

    count += rows.length;
    lastId = rows[rows.length - 1].id;
  }

  if (file !== undefined) {
    fs.writeSync(file, 'COMMIT;\n');
    fs.closeSync(file);
  }

  return count;
};

// Says what exists in MSSQL but has no place in the original, so nothing is lost unnoticed
const reportLeftOut = async ({ query, schema, typesByTable }) => {
  const from = (table) => `${quoteMssqlName(schema)}.${quoteMssqlName(table)}`;

  for (const [table, types] of Object.entries(typesByTable)) {
    if (SKIPPED_TABLES.includes(table)) {
      continue;
    }

    if (!TABLES[table]) {
      const [{ total }] = await query(`SELECT COUNT(*) AS total FROM ${from(table)}`);
      console.log(`Not exported: table ${table} (${total} rows)`);
      continue;
    }

    const columns = getColumns(table);
    for (const column of Object.keys(types).filter((name) => !columns.includes(name))) {
      const [{ total }] = await query(
        `SELECT COUNT(${quoteMssqlName(column)}) AS total FROM ${from(table)}`,
      );
      console.log(`Not exported: ${table}.${column} (${total} rows with a value)`);
    }
  }
};

const writeFiles = async ({ query, schema, typesByTable, outDir }) => {
  // The export holds password hashes and tokens, so keep it out of any repository
  fs.writeFileSync(path.join(outDir, '.gitignore'), '*\n');
  fs.writeFileSync(path.join(outDir, '000_check.sql'), buildCheckSql(), { mode: 0o600 });

  const counts = {};
  const problems = [];

  for (const [index, table] of Object.keys(TABLES).entries()) {
    const fileName = `${String(index + 1).padStart(3, '0')}_${table}.sql`;

    counts[table] = await exportTable({
      query,
      schema,
      table,
      types: typesByTable[table],
      filePath: path.join(outDir, fileName),
      problems,
    });

    console.log(`${table}: ${counts[table]} rows`);
  }

  if (problems.length > 0) {
    throw new Error(
      `${problems.length} values cannot be loaded into Postgres. Fix them and run again:\n${problems.slice(0, 20).join('\n')}`,
    );
  }

  fs.writeFileSync(path.join(outDir, '999_verify.sql'), buildVerifySql(counts), { mode: 0o600 });
};

const exportForPostgres = async ({ query, schema, outDir }) => {
  fs.mkdirSync(outDir, { recursive: true, mode: 0o700 });

  if (fs.readdirSync(outDir).length > 0) {
    throw new Error(`${outDir} is not empty`);
  }

  const metadata = await query(
    `SELECT TABLE_NAME AS table_name, COLUMN_NAME AS column_name, DATA_TYPE AS data_type
    FROM INFORMATION_SCHEMA.COLUMNS WHERE TABLE_SCHEMA = @schema`,
    { schema },
  );

  const typesByTable = {};
  metadata.forEach((row) => {
    typesByTable[row.table_name] = typesByTable[row.table_name] || {};
    typesByTable[row.table_name][row.column_name] = row.data_type;
  });

  const missing = Object.keys(TABLES).flatMap((table) =>
    getColumns(table)
      .filter((column) => !(typesByTable[table] && typesByTable[table][column]))
      .map((column) => `${table}.${column}`),
  );

  if (missing.length > 0) {
    throw new Error(
      `Schema "${schema}" lacks: ${missing.join(', ')}. Check DATABASE_SCHEMA and that the upgrade scripts in database/mssql/upgrade have run.`,
    );
  }

  // A partial export would load as if it were complete, so remove everything on any failure
  try {
    await writeFiles({ query, schema, typesByTable, outDir });
  } catch (error) {
    fs.readdirSync(outDir).forEach((fileName) => fs.unlinkSync(path.join(outDir, fileName)));
    throw error;
  }

  await reportLeftOut({ query, schema, typesByTable });
};

const main = async () => {
  const outDir = process.argv[2];

  if (!outDir) {
    console.error('Usage: npm run db:export-for-postgres -- /absolute/path/to/empty-folder');
    process.exitCode = 1;
    return;
  }

  const { server, host } = knexfile.connection;

  if (!server && !host) {
    console.error(
      'No database configured. Set DATABASE_URL (or DATABASE_HOST, DATABASE_USERNAME and DATABASE_NAME) in server/.env or the environment.',
    );
    process.exitCode = 1;
    return;
  }

  const pool = new sql.ConnectionPool({
    ...knexfile.connection,
    server: server || host,
    requestTimeout: 5 * 60 * 1000,
  });

  const query = async (text, params = {}) => {
    const request = pool.request();
    Object.entries(params).forEach(([name, value]) => request.input(name, value));

    const { recordset } = await request.query(text);
    return recordset;
  };

  try {
    await pool.connect();
    await exportForPostgres({ query, schema: getDatabaseSchema(), outDir: path.resolve(outDir) });
    console.log(`Done. SQL files are in ${path.resolve(outDir)}`);
  } catch (error) {
    console.error(error.message);
    process.exitCode = 1;
  } finally {
    await pool.close();
  }
};

if (require.main === module) {
  main();
}

module.exports = { exportForPostgres };
