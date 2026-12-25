// From the repository root:
// npm install --prefix .tools/sql-check --no-save @electric-sql/pglite
// node tool/validate_membership_sql.mjs
// A supplementary SQL/RLS check, not a replacement for Supabase's pgTAP suite.
// Also exercises the GENERATED SQL Editor installer against every migration
// prefix, repeated installs, preserved rows, Auth variants and schema drift.
import { PGlite } from '../.tools/sql-check/node_modules/@electric-sql/pglite/dist/index.js';
import fs from 'node:fs/promises';

async function createFixture({ passkeys = true, publicDefaults = false } = {}) {
const db = new PGlite();
await db.exec(`
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
create schema realtime;
create schema extensions;
create table auth.users(id uuid primary key,is_anonymous boolean,email text,encrypted_password text,phone text,raw_app_meta_data jsonb not null default '{}');
create table auth.identities(id uuid primary key,user_id uuid references auth.users(id),provider text,provider_id text,identity_data jsonb);
create table auth.webauthn_credentials(id uuid primary key,user_id uuid references auth.users(id),credential_id bytea,public_key bytea);
create function auth.uid() returns uuid language sql stable as $$
select coalesce(nullif(current_setting('request.jwt.claim.sub',true),''),
nullif(current_setting('request.jwt.claims',true),'')::jsonb->>'sub')::uuid;
$$;
create function realtime.topic() returns text language sql stable as $$select current_setting('realtime.topic',true)$$;
grant usage on schema public,auth,realtime,extensions to anon,authenticated,service_role;
create table realtime.messages(id bigserial primary key,topic text,extension text,payload jsonb);
alter table realtime.messages enable row level security;
grant select,insert on realtime.messages to authenticated;
grant usage on sequence realtime.messages_id_seq to authenticated;
create function extensions.digest(bytea,text) returns bytea language sql immutable as $$select sha256($1)$$;

-- Minimal assertion functions matching this repository's pgTAP calls. They run
-- with invoker privileges: dynamic SQL still exercises the authenticated RLS.
create sequence extensions.test_number;
grant usage,select on sequence extensions.test_number to public;
create function extensions.no_plan() returns text language sql as $$select 'no_plan'::text$$;
create function extensions.ok(condition boolean,label text) returns text language plpgsql as $$
begin
if not coalesce(condition,false) then raise exception 'FAIL: %',label; end if;
return 'ok '||nextval('extensions.test_number')||' '||label;
end;$$;
create function extensions."is"(actual anyelement,expected anyelement,label text) returns text language plpgsql as $$
begin
if actual is distinct from expected then raise exception 'FAIL: %; expected %, got %',label,expected,actual; end if;
return 'ok '||nextval('extensions.test_number')||' '||label;
end;$$;
create function extensions.has_table(schema_name text,table_name text,label text) returns text language sql as $$
select extensions.ok(to_regclass(quote_ident(schema_name)||'.'||quote_ident(table_name)) is not null,label);
$$;
create function extensions.lives_ok(statement text,label text) returns text language plpgsql as $$
begin
begin execute statement; exception when others then raise exception 'FAIL: %; SQLSTATE %: %',label,sqlstate,sqlerrm; end;
return 'ok '||nextval('extensions.test_number')||' '||label;
end;$$;
create function extensions.throws_ok(statement text,expected_state text,expected_message text,label text) returns text language plpgsql as $$
declare observed_state text; observed_message text;
begin
begin execute statement; exception when others then observed_state=sqlstate; observed_message=sqlerrm; end;
if observed_state is distinct from expected_state then raise exception 'FAIL: %; expected state %, got % (%)',label,expected_state,observed_state,observed_message; end if;
if expected_message is not null and observed_message is distinct from expected_message then raise exception 'FAIL: %; expected message %, got %',label,expected_message,observed_message; end if;
return 'ok '||nextval('extensions.test_number')||' '||label;
end;$$;
create function extensions.finish() returns setof text language sql as $$select 'finished'::text$$;
`);
if (!passkeys) await db.exec('drop table auth.webauthn_credentials');
if (publicDefaults) await db.exec('alter default privileges in schema public grant all on tables to anon,authenticated,service_role; alter default privileges in schema public grant all on functions to anon,authenticated,service_role;');
return db;
}

try {
const db = await createFixture();
for (const file of ['supabase/migrations/20261126000000_rooms.sql','supabase/migrations/20261127000000_server_membership.sql','supabase/migrations/20261127010000_push_devices.sql','supabase/migrations/20261127020000_account_devices.sql','supabase/migrations/20261127030000_seed_accounts.sql']) {
  const source=(await fs.readFile(file,'utf8')).replace(/create extension if not exists pgcrypto with schema extensions;/i,'');
  await db.exec(source);
  console.log(`Applied ${file}`);
}
let count=0;
for (const file of ['supabase/tests/database/rooms_test.sql','supabase/tests/database/membership_test.sql','supabase/tests/database/push_test.sql','supabase/tests/database/account_devices_test.sql','supabase/tests/database/seed_accounts_test.sql']) {
  const source=(await fs.readFile(file,'utf8')).replace(/create extension if not exists pgtap with schema extensions;/i,'');
  const results=await db.exec(source);
  const assertions=results.flatMap(result=>result.rows).flatMap(row=>Object.values(row))
    .filter(value=>typeof value==='string'&&value.startsWith('ok '));
  count+=assertions.length;
  console.log(`${file}: ${assertions.length} assertions passed`);
}
console.log(`PostgreSQL WASM: ${count} migration/RLS/RPC assertions passed. Supabase auth/realtime schemas and digest() supplied by test fixture; pgTAP calls reproduced with fail-fast invoker functions.`);
await db.close();

const migrations = [
  '20261126000000_rooms.sql','20261127000000_server_membership.sql',
  '20261127010000_push_devices.sql','20261127020000_account_devices.sql',
  '20261127030000_seed_accounts.sql',
];
const suites = ['rooms','membership','push','account_devices','seed_accounts'];
const installer = (await fs.readFile('supabase/INSTALL_OR_UPDATE.sql','utf8'))
  .replace(/create extension if not exists pgcrypto with schema extensions;/gi,'');
let installerAssertions=0, scenarioChecks=0;
function check(condition,label) {
  if (!condition) throw new Error('FAIL installer: '+label);
  scenarioChecks++;
}
async function runSuites(db) {
  let count=0;
  for (const suite of suites) {
    const source=(await fs.readFile('supabase/tests/database/'+suite+'_test.sql','utf8'))
      .replace(/create extension if not exists pgtap with schema extensions;/i,'');
    const results=await db.exec(source);
    count+=results.flatMap(r=>r.rows).flatMap(row=>Object.values(row))
      .filter(value=>typeof value==='string'&&value.startsWith('ok ')).length;
  }
  return count;
}
async function applyPrefix(db,length) {
  for (const file of migrations.slice(0,length)) {
    await db.exec((await fs.readFile('supabase/migrations/'+file,'utf8'))
      .replace(/create extension if not exists pgcrypto with schema extensions;/i,''));
  }
}
async function seedPreservationFixture(db,length) {
  if (!length) return;
  await db.exec(`
    insert into auth.users(id,is_anonymous) values
      ('10000000-0000-0000-0000-000000000001',true),
      ('10000000-0000-0000-0000-000000000002',true);
    insert into public.rooms(id,creator_id,creator_public_key,is_private,encrypted_metadata,
      auth_verifier_hash,room_salt,public_metadata_key,mls_group_info)
    select '20000000-0000-0000-0000-000000000001'::uuid,'10000000-0000-0000-0000-000000000001'::uuid,
      encode(decode(repeat('01',32),'hex'),'base64'),false,'preserved-public-ciphertext',
      null,decode(repeat('02',16),'hex'),decode(repeat('03',32),'hex'),decode('04','hex')
    union all select '20000000-0000-0000-0000-000000000002'::uuid,'10000000-0000-0000-0000-000000000001'::uuid,
      encode(decode(repeat('01',32),'hex'),'base64'),true,'preserved-private-ciphertext',
      repeat('a',64),decode(repeat('02',16),'hex'),null,decode('04','hex');
  `);
  if (length>=2) await db.exec(`
    insert into public.room_members(room_id,user_id,public_key,encrypted_profile,status)
    select id,'10000000-0000-0000-0000-000000000002',encode(decode(repeat('05',32),'hex'),'base64'),
      case when is_private then 'preserved-private-profile' else 'legacy-public-profile' end,'banned'
    from public.rooms;
  `);
  if (length>=3) await db.exec(`
    insert into public.push_devices(id,user_id,token,platform,unread_count) values
      ('30000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002',repeat('t',30),'android',7);
    insert into public.push_events(room_id,message_id,sender_id) values
      ('20000000-0000-0000-0000-000000000001','40000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001');
    insert into public.push_rate_limits(user_id,requests) values ('10000000-0000-0000-0000-000000000001',4);
  `);
  if (length>=4) await db.exec(`
    update public.room_members m set encrypted_profile='' from public.rooms r where r.id=m.room_id and not r.is_private;
    insert into public.room_account_bans(room_id,user_id) select room_id,user_id from public.room_members where status='banned';
  `);
}
async function snapshot(db) {
  const result={};
  for (const table of ['rooms','room_members','room_bans','push_devices','push_events','push_rate_limits','room_account_bans']) {
    const exists=await db.query('select to_regclass($1) as relation',['public.'+table]);
    if (exists.rows[0].relation) result[table]=(await db.query('select to_jsonb(t) as row from public.'+table+' t order by to_jsonb(t)::text')).rows.map(r=>r.row);
  }
  return result;
}
async function assertInstalled(db) {
  const result=await db.query(`select public.seed_account_protocol_version() as protocol,
    to_regnamespace('_veil_install_check') is null as cleaned,
    (select array_agg(a.attname order by k.ordinality) from pg_constraint c
      cross join lateral unnest(c.conkey) with ordinality k(attnum,ordinality)
      join pg_attribute a on a.attrelid=c.conrelid and a.attnum=k.attnum
      where c.conrelid='public.room_members'::regclass and c.contype='p') as key`);
  check(result.rows[0].protocol===1,'seed-account protocol ready');
  check(result.rows[0].cleaned,'reference schema removed');
  check(result.rows[0].key.join(',')==='room_id,user_id,public_key','account-device primary key');
}
for (let prefix=0;prefix<=5;prefix++) {
  const db=await createFixture();
  try {
    await applyPrefix(db,prefix);
    await seedPreservationFixture(db,prefix);
    const before=await snapshot(db);
    await db.exec(installer);
    await assertInstalled(db);
    const first=await snapshot(db);
    for (const [table,rows] of Object.entries(before)) {
      const expected=structuredClone(rows);
      if (prefix<4&&table==='room_members') for (const row of expected) {
        if (row.room_id==='20000000-0000-0000-0000-000000000001') row.encrypted_profile='';
      }
      check(JSON.stringify(first[table])===JSON.stringify(expected),'preserve '+table+' from prefix '+prefix);
    }
    if (prefix) check(first.room_members.length===(prefix===1?2:4),'owner memberships and existing devices preserved');
    if (prefix>=2) check(first.room_account_bans.length===2,'banned accounts backfilled/preserved');
    await db.exec(installer);
    await assertInstalled(db);
    check(JSON.stringify(await snapshot(db))===JSON.stringify(first),'second installer run preserves every row');
    // The existing SQL suites assert exact room counts in their own fixtures.
    await db.exec("delete from auth.users where id in ('10000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000002')");
    const assertions=await runSuites(db);
    installerAssertions+=assertions;
    console.log('Installer prefix '+prefix+'/5, installed twice: '+assertions+' SQL/RLS/RPC assertions passed; data preserved.');
  } finally { await db.close(); }
}
for (const options of [{passkeys:false},{publicDefaults:true}]) {
  const db=await createFixture(options);
  try {
    await db.exec(installer);
    await db.exec(installer);
    await assertInstalled(db);
    if (!options.passkeys && options.passkeys!==undefined) {
      // An Auth upgrade that adds passkeys requires guards; rerunning must fail closed.
      await db.exec('create table auth.webauthn_credentials(id uuid primary key,user_id uuid references auth.users(id),credential_id bytea,public_key bytea)');
      let failed=false;
      try { await db.exec(installer); } catch { failed=true; await db.exec('rollback'); }
      check(failed,'new passkey table without guard is detected');
    }
    console.log('Installer compatibility '+JSON.stringify(options)+': installed twice.');
  } finally { await db.close(); }
}
for (const [label,prefix,damage] of [
  ['partial membership',1,'create table public.room_members(room_id uuid)'],
  ['missing column',5,'alter table public.rooms drop column encrypted_metadata'],
  ['incorrect primary key',5,'alter table public.room_members drop constraint room_members_pkey; alter table public.room_members add primary key(room_id,user_id)'],
  ['disabled RLS',5,'alter table public.room_members disable row level security'],
  ['missing RPC',5,'drop function public.leave_room_device(uuid,text)'],
  ['changed RPC body',5,`create or replace function public.seed_account_protocol_version() returns integer language sql stable set search_path='' as $$ select 999 $$`],
  ['disabled auth guard',5,'alter table auth.users disable trigger veil_seed_credentials_immutable'],
  ['missing optional passkey guard',5,'drop trigger veil_seed_passkeys_immutable on auth.webauthn_credentials'],
  ['unsafe table grant',5,'grant insert on public.room_members to authenticated'],
  ['unsafe function grant',5,'grant execute on function public.claim_message_push(uuid,uuid,uuid) to authenticated'],
  ['missing service RPC grant',5,'revoke execute on function public.seed_account_protocol_version() from service_role'],
  ['missing service table grant',5,'revoke update on public.push_devices from service_role'],
  ['extra permissive policy',5,'create policy insecure_extra on public.room_members for select to anon using(true)'],
  ['changed check constraint',5,`alter table public.rooms drop constraint rooms_salt_size; alter table public.rooms add constraint rooms_salt_size check(true)`],
  ['missing secondary index',5,'drop index public.room_members_key'],
  ['out-of-order table',0,'create table public.push_events(id uuid)'],
]) {
  const db=await createFixture();
  try {
    await applyPrefix(db,prefix);
    await seedPreservationFixture(db,prefix);
    await db.exec(damage);
    const before=await snapshot(db);
    let failed=false;
    try { await db.exec(installer); } catch (error) { failed=true; await db.exec('rollback'); }
    check(failed,label+' rejected');
    check(JSON.stringify(await snapshot(db))===JSON.stringify(before),label+' leaves data unchanged');
    check((await db.query("select to_regnamespace('_veil_install_check') is null as cleaned")).rows[0].cleaned,label+' rolls validation schema back');
    console.log('Installer rejected '+label+' atomically.');
  } finally { await db.close(); }
}
{
  // This passes the initial empty-app-schema checks and fails only when the
  // final seed migration attempts a BEFORE trigger on the incompatible view.
  // All earlier actual table/row changes must remain uncommitted and roll back.
  const db=await createFixture();
  try {
    await db.exec('drop table auth.webauthn_credentials; create view auth.webauthn_credentials as select null::uuid as id,null::uuid as user_id');
    let failed=false;
    try { await db.exec(installer); } catch (error) { failed=true; await db.exec('rollback'); }
    check(failed,'late seed-auth failure rejected');
    check(Object.keys(await snapshot(db)).length===0,'late error rolls back all earlier app migrations');
    const result=await db.query("select to_regnamespace('_veil_install_check') is null as cleaned,(select count(*) from pg_trigger where tgname like 'veil_seed_%')::integer as triggers,to_regprocedure('public.seed_account_protocol_version()') is null as no_protocol");
    check(result.rows[0].cleaned&&result.rows[0].triggers===0&&result.rows[0].no_protocol,'late error rolls back auth guards and reference schema');
    console.log('Installer late seed-auth error: all earlier migrations rolled back.');
  } finally { await db.close(); }
}
console.log('Generated installer: '+installerAssertions+' SQL/RLS/RPC assertions and '+scenarioChecks+' installation/preservation/rejection checks passed.');
} catch (error) {
  console.error(error.message);
  if (error.where) console.error(error.where);
  process.exitCode=1;
}
