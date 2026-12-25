// Generate the SQL Editor installer from the reviewed migrations, without dependencies.
// The reference schema is created and removed inside the installation transaction.
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const migrationDir = path.join(root, 'supabase', 'migrations');
const files = [
  '20261126000000_rooms.sql',
  '20261127000000_server_membership.sql',
  '20261127010000_push_devices.sql',
  '20261127020000_account_devices.sql',
  '20261127030000_seed_accounts.sql',
];
const discovered = fs.readdirSync(migrationDir).filter(name => name.endsWith('.sql')).sort();
if (JSON.stringify(discovered) !== JSON.stringify(files)) throw new Error('Installer inputs changed: review migration stages before regenerating.');

// Function bodies, comments and strings may contain semicolons or BEGIN/COMMIT.
function splitStatements(source) {
  const result = [];
  let start = 0, state = '', dollar = '', depth = 0;
  for (let i = 0; i < source.length; i++) {
    const c = source[i], next = source[i + 1];
    if (state === 'line') { if (c === '\n') state = ''; }
    else if (state === 'block') {
      if (c === '/' && next === '*') { depth++; i++; }
      else if (c === '*' && next === '/') { if (--depth === 0) state = ''; i++; }
    } else if (state === 'single' || state === 'double') {
      const quote = state === 'single' ? "'" : '"';
      if (c === quote && next === quote) i++;
      else if (c === quote) state = '';
    } else if (state === 'dollar') {
      if (source.startsWith(dollar, i)) { i += dollar.length - 1; state = ''; }
    } else if (c === '-' && next === '-') { state = 'line'; i++; }
    else if (c === '/' && next === '*') { state = 'block'; depth = 1; i++; }
    else if (c === "'") state = 'single';
    else if (c === '"') state = 'double';
    else if (c === '$') {
      const match = source.slice(i).match(/^\$(?:[A-Za-z_][A-Za-z_0-9]*)?\$/);
      if (match) { dollar = match[0]; state = 'dollar'; i += dollar.length - 1; }
    } else if (c === ';') { result.push(source.slice(start, i)); start = i + 1; }
  }
  if (state && state !== 'line') throw new Error('Unclosed SQL quotation or comment.');
  if (source.slice(start).trim()) result.push(source.slice(start));
  return result;
}
const meaningful = statement => statement.replace(/^(?:\s|--[^\n]*(?:\n|$)|\/\*[\s\S]*?\*\/)+/, '').trim();
const bodies = files.map(file => {
  const source = fs.readFileSync(path.join(migrationDir, file), 'utf8');
  if (source.includes('\0')) throw new Error(`Damaged migration: ${file}`);
  const statements = splitStatements(source);
  if (!/^begin$/i.test(meaningful(statements[0])) || !/^commit$/i.test(meaningful(statements.at(-1)))) throw new Error(`Expected outer BEGIN/COMMIT in ${file}`);
  const inner = statements.slice(1, -1);
  if (inner.some(s => /^(?:begin|commit|rollback)\b/i.test(meaningful(s)))) throw new Error(`Unexpected transaction boundary in ${file}`);
  return inner.join(';\n').trim() + ';';
});
const tableStages = [['rooms'], ['room_members','room_bans'], ['push_devices','push_events','push_rate_limits'], ['room_account_bans']];
const tables = tableStages.flat();
const functions = [...new Set(bodies.flatMap(body => [...body.matchAll(/create\s+(?:or\s+replace\s+)?function\s+public\.([a-z_][a-z_0-9]*)/gi)].map(match => match[1])))];
const seedFunctions = [...bodies[4].matchAll(/create\s+function\s+public\.([a-z_][a-z_0-9]*)/gi)].map(match => match[1]);
const literals = names => names.map(name => `'${name}'`).join(',');
const scratch = '_veil_install_check';
const normalize = expression => `${scratch}.normalize(${expression})`;
function shadow(body) {
  return body.replace(/\bpublic\./g, `${scratch}.`)
    .replace(/\bon\s+realtime\.messages\b/gi, `on ${scratch}.__realtime_messages`)
    .replace(/\bon\s+auth\.(users|identities|webauthn_credentials)\b/gi, (_, table) => `on ${scratch}.__auth_${table}`);
}
function execute(body, tag, condition = 'true') {
  const delimiter = `$veil_sql_${tag}$`;
  if (body.includes(delimiter)) throw new Error('Installer dollar delimiter collision.');
  return `DO $veil_step_${tag}$\nBEGIN\n  IF ${condition} THEN\n    EXECUTE ${delimiter}\n${body}\n${delimiter};\n  END IF;\nEND\n$veil_step_${tag}$;\n\n`;
}
// Both sides are described by the SAME PostgreSQL server, avoiding differences
// in pg_get_* output across PostgreSQL releases. No fixed server fingerprints.
const relationFilter = alias => `${alias}.relname IN (${literals(tables)})`;
const rolePrivileges = (kind, oid) => {
  const privileges = kind === 'table' ? ['SELECT','INSERT','UPDATE','DELETE','TRUNCATE','REFERENCES','TRIGGER'] : ['EXECUTE'];
  return `(SELECT jsonb_object_agg(role_name||':'||privilege,has_${kind}_privilege(role_name,${oid},privilege)) FROM (VALUES ('anon'),('authenticated')) AS roles(role_name) CROSS JOIN (VALUES ${privileges.map(p => `('${p}')`).join(',')}) AS privileges(privilege))`;
};
const catalogs = [
  ['tables', schema => `SELECT c.relname AS identity,jsonb_build_array(c.relkind,c.relpersistence,c.relrowsecurity,c.relforcerowsecurity,${rolePrivileges('table','c.oid')}) AS definition FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${schema}' AND ${relationFilter('c')}`],
  ['columns', schema => `SELECT c.relname||'.'||a.attname AS identity,jsonb_build_array(a.attnum,format_type(a.atttypid,a.atttypmod),a.attnotnull,a.attidentity,a.attgenerated,a.attcollation,a.attndims,${normalize('pg_get_expr(d.adbin,d.adrelid)')}) AS definition FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace JOIN pg_attribute a ON a.attrelid=c.oid LEFT JOIN pg_attrdef d ON d.adrelid=c.oid AND d.adnum=a.attnum WHERE n.nspname='${schema}' AND ${relationFilter('c')} AND a.attnum>0 AND NOT a.attisdropped`],
  ['constraints', schema => `SELECT c.relname||'.'||k.conname AS identity,jsonb_build_array(k.contype,k.convalidated,k.condeferrable,k.condeferred,${normalize('pg_get_constraintdef(k.oid,true)')}) AS definition FROM pg_constraint k JOIN pg_class c ON c.oid=k.conrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${schema}' AND ${relationFilter('c')}`],
  ['indexes', schema => `SELECT c.relname||'.'||i.relname AS identity,jsonb_build_array(x.indisvalid,x.indisready,x.indislive,${normalize('pg_get_indexdef(i.oid)')}) AS definition FROM pg_index x JOIN pg_class c ON c.oid=x.indrelid JOIN pg_class i ON i.oid=x.indexrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE n.nspname='${schema}' AND ${relationFilter('c')}`],
  ['functions', schema => `SELECT p.proname||'('||oidvectortypes(p.proargtypes)||')' AS identity,jsonb_build_array(${normalize('pg_get_functiondef(p.oid)')},${rolePrivileges('function','p.oid')}) AS definition FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='${schema}' AND p.proname IN (${literals(functions)})`],
  ['policies', schema => `SELECT ${normalize("quote_ident(n.nspname)||'.'||quote_ident(c.relname)")}||'.'||p.polname AS identity,jsonb_build_array(p.polcmd,p.polpermissive,p.polroles,${normalize('pg_get_expr(p.polqual,p.polrelid)')},${normalize('pg_get_expr(p.polwithcheck,p.polrelid)')}) AS definition FROM pg_policy p JOIN pg_class c ON c.oid=p.polrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE (n.nspname='${schema}' AND ${relationFilter('c')}) OR ${schema === scratch ? `(n.nspname='${scratch}' AND c.relname='__realtime_messages')` : `(n.nspname='realtime' AND c.relname='messages' AND p.polname IN ('rooms_realtime_receive','rooms_realtime_send'))`}`],
  ['triggers', schema => `SELECT ${normalize("quote_ident(n.nspname)||'.'||quote_ident(c.relname)")}||'.'||t.tgname AS identity,jsonb_build_array(t.tgenabled,${normalize('pg_get_triggerdef(t.oid,true)')}) AS definition FROM pg_trigger t JOIN pg_class c ON c.oid=t.tgrelid JOIN pg_namespace n ON n.oid=c.relnamespace WHERE NOT t.tgisinternal AND ((n.nspname='${schema}' AND ${relationFilter('c')}) OR ${schema === scratch ? `(n.nspname='${scratch}' AND c.relname LIKE '__auth_%')` : `(n.nspname='auth' AND t.tgname IN ('veil_seed_credentials_immutable','veil_seed_identities_immutable','veil_seed_passkeys_immutable'))`})`],
];
let sql = `-- Veil account, device, notification and seed-account schema.
-- GENERATED by node tool/build_supabase_installer.mjs from the five reviewed migrations.
-- Paste this WHOLE file into Supabase SQL Editor and run as the project migration owner.
-- Supports a fresh project or any completely applied prefix of these migrations.
-- Repeating this installer is safe, including all seed-account auth triggers.
-- Existing rows are preserved, except the reviewed account-device migration's
-- removal of reversible public profiles. Incompatible/partially edited schemas
-- fail closed: inspect and repair them manually; do not drop populated tables.
-- A validation schema is created and removed in this transaction.
-- No auth settings, Edge Functions, secrets or publications are deployed.
BEGIN;
SET LOCAL search_path = pg_catalog;
SELECT pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended('veil:sql-editor-installer',0));
DO $veil_preflight$
DECLARE stage integer := -1; seen_gap boolean := false; group_names text[]; present integer;
BEGIN
  IF to_regnamespace('${scratch}') IS NOT NULL THEN RAISE EXCEPTION 'Reserved validation schema ${scratch} already exists; inspect it manually before installation'; END IF;
  IF to_regclass('auth.users') IS NULL OR to_regclass('auth.identities') IS NULL OR to_regclass('realtime.messages') IS NULL OR to_regprocedure('auth.uid()') IS NULL OR to_regprocedure('realtime.topic()') IS NULL OR NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='anon') OR NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='authenticated') OR NOT EXISTS(SELECT 1 FROM pg_roles WHERE rolname='service_role') THEN RAISE EXCEPTION 'Veil requires the standard Supabase Auth, Realtime and API roles'; END IF;
${tableStages.map((names, i) => `  group_names := ARRAY[${literals(names)}];
  SELECT count(*) INTO present FROM unnest(group_names) AS names(name) WHERE to_regclass('public.'||name) IS NOT NULL;
  IF present NOT IN (0,cardinality(group_names)) OR (seen_gap AND present>0) THEN RAISE EXCEPTION 'Veil migration ${files[i]} has an incomplete or out-of-order schema; transaction rolled back'; END IF;
  IF present=0 THEN seen_gap:=true; ELSE stage:=${i}; END IF;`).join('\n')}
  IF EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace WHERE n.nspname='public' AND p.proname IN (${literals(seedFunctions)})) OR EXISTS(SELECT 1 FROM pg_trigger WHERE tgname IN ('veil_seed_credentials_immutable','veil_seed_identities_immutable','veil_seed_passkeys_immutable')) THEN
    IF stage<>3 THEN RAISE EXCEPTION 'Seed-account guards require all earlier Veil migrations'; END IF;
    stage:=4;
  END IF;
  PERFORM set_config('veil.install_stage',stage::text,true);
END
$veil_preflight$;
CREATE SCHEMA ${scratch};
-- Match public's schema-specific defaults for the reference objects. Global
-- defaults already apply to both schemas. No public defaults are modified.
DO $veil_defaults$
DECLARE item record;
BEGIN
  FOR item IN SELECT d.defaclobjtype,a.privilege_type,a.grantee,a.is_grantable FROM pg_default_acl d CROSS JOIN LATERAL aclexplode(d.defaclacl) a WHERE d.defaclnamespace='public'::regnamespace AND d.defaclrole=current_user::regrole AND d.defaclobjtype IN ('r','f') LOOP
    EXECUTE format('ALTER DEFAULT PRIVILEGES IN SCHEMA ${scratch} GRANT %s ON %s TO %s%s',item.privilege_type,CASE item.defaclobjtype WHEN 'r' THEN 'TABLES' ELSE 'FUNCTIONS' END,CASE WHEN item.grantee=0 THEN 'PUBLIC' ELSE quote_ident(pg_get_userbyid(item.grantee)) END,CASE WHEN item.is_grantable THEN ' WITH GRANT OPTION' ELSE '' END);
  END LOOP;
END
$veil_defaults$;
CREATE TABLE ${scratch}.__realtime_messages (LIKE realtime.messages);
CREATE TABLE ${scratch}.__auth_users (LIKE auth.users);
CREATE TABLE ${scratch}.__auth_identities (LIKE auth.identities);
DO $veil_passkey_fixture$
BEGIN
  IF to_regclass('auth.webauthn_credentials') IS NOT NULL THEN EXECUTE 'CREATE TABLE ${scratch}.__auth_webauthn_credentials (LIKE auth.webauthn_credentials)'; END IF;
END
$veil_passkey_fixture$;
CREATE FUNCTION ${scratch}.normalize(value text) RETURNS text LANGUAGE sql IMMUTABLE AS $veil_normalize$
  SELECT replace(replace(replace(replace(replace(value,'${scratch}.__realtime_messages','realtime.messages'),'${scratch}.__auth_webauthn_credentials','auth.webauthn_credentials'),'${scratch}.__auth_identities','auth.identities'),'${scratch}.__auth_users','auth.users'),'${scratch}.','public.');
$veil_normalize$;
CREATE FUNCTION ${scratch}.assert_compatible() RETURNS void LANGUAGE plpgsql AS $veil_assert$
DECLARE difference text;
BEGIN
${catalogs.map(([name, query]) => `  WITH expected AS (${query(scratch)}), actual AS (${query('public')}), mismatches AS ((SELECT * FROM expected EXCEPT SELECT * FROM actual) UNION ALL (SELECT * FROM actual EXCEPT SELECT * FROM expected)) SELECT identity INTO difference FROM mismatches ORDER BY identity LIMIT 1;
  IF FOUND THEN RAISE EXCEPTION 'Incompatible Veil ${name}: %. Installation rolled back; inspect the schema before retrying',difference; END IF;`).join('\n')}
  -- These capabilities are explicitly required by the service-only push and
  -- phrase-account RPCs. Other service-role defaults may legitimately vary.
  IF EXISTS(SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid=c.relnamespace
      CROSS JOIN (VALUES ('SELECT'),('INSERT'),('UPDATE'),('DELETE'),('TRUNCATE'),('REFERENCES'),('TRIGGER')) AS permissions(privilege)
      WHERE n.nspname='public' AND c.relname IN ('push_devices','push_events','push_rate_limits')
        AND NOT has_table_privilege('service_role',c.oid,privilege))
      OR EXISTS(SELECT 1 FROM pg_proc p JOIN pg_namespace n ON n.oid=p.pronamespace
        WHERE n.nspname='public' AND p.proname IN ('claim_message_push','seed_account_protocol_version')
          AND NOT has_function_privilege('service_role',p.oid,'EXECUTE')) THEN
    RAISE EXCEPTION 'Incompatible Veil service-role grants. Installation rolled back';
  END IF;
END
$veil_assert$;
-- Rebuild the installed version in isolation and validate before touching data.
`;
for (let i = 0; i < bodies.length; i++) sql += execute(shadow(bodies[i]), `reference_${i}`, `current_setting('veil.install_stage')::integer >= ${i}`);
sql += `SELECT ${scratch}.assert_compatible();\n\n`;
for (let i = 0; i < bodies.length; i++) {
  const condition = `current_setting('veil.install_stage')::integer < ${i}`;
  sql += `-- ${files[i]}\n` + execute(bodies[i], `apply_${i}`, condition);
  sql += execute(shadow(bodies[i]), `complete_reference_${i}`, condition);
}
sql += `-- Verify the completed schema before committing any changes.\nSELECT ${scratch}.assert_compatible();
DROP SCHEMA ${scratch} CASCADE;
COMMIT;
SELECT 'Veil SQL installed. Deploy the seed-account Edge Function separately.' AS status;
`;
fs.writeFileSync(path.join(root, 'supabase', 'INSTALL_OR_UPDATE.sql'), sql);
console.log(`Generated INSTALL_OR_UPDATE.sql from ${files.length} migrations (${Buffer.byteLength(sql)} bytes).`);
