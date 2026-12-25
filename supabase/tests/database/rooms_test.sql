-- Execute with `supabase test db` against the LOCAL development project.
-- Test identities, encrypted-looking payloads and proof keys are synthetic.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path = public, extensions;
select no_plan();

select has_table('public', 'rooms', 'Room discovery table exists');
select ok((select relrowsecurity from pg_class where oid = 'public.rooms'::regclass), 'Rooms enforce RLS');
select ok((select relrowsecurity from pg_class where oid = 'realtime.messages'::regclass), 'Realtime already enforces RLS');
select is((select count(*)::integer from pg_policies where schemaname = 'public' and tablename = 'rooms'), 4, 'Room CRUD has four explicit policies');
select is((select count(*)::integer from pg_policies where schemaname = 'realtime' and tablename = 'messages' and policyname in ('rooms_realtime_receive', 'rooms_realtime_send')), 2, 'Both Realtime authorization policies exist');
select is((select count(*)::integer from pg_publication_tables where schemaname = 'public' and tablename = 'rooms'), 0, 'Rooms are not a Postgres Changes message stream');

insert into auth.users (id, is_anonymous) values
  ('00000000-0000-4000-8000-000000000001', true),
  ('00000000-0000-4000-8000-000000000002', true);

set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000001","role":"authenticated","is_anonymous":true}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);

select lives_ok($sql$
  insert into public.rooms (id, creator_public_key, is_private, encrypted_metadata, room_salt, public_metadata_key, mls_group_info)
  values ('10000000-0000-4000-8000-000000000001', encode(decode(repeat('11',32),'hex'),'base64'), false, 'ciphertext-public', decode(repeat('22',16),'hex'), decode(repeat('33',32),'hex'), decode('01','hex'));
$sql$, 'Signed-in anonymous user can create a public room');

select lives_ok($sql$
  insert into public.rooms (id, creator_public_key, is_private, encrypted_metadata, auth_verifier_hash, room_salt, mls_group_info)
  values ('10000000-0000-4000-8000-000000000002', encode(decode(repeat('11',32),'hex'),'base64'), true, 'ciphertext-private', encode(extensions.digest(decode(repeat('44',32),'hex'),'sha256'),'hex'), decode(repeat('55',16),'hex'), decode('02','hex'));
$sql$, 'Signed-in anonymous user can create a private room');

select is((select creator_id from public.rooms where id = '10000000-0000-4000-8000-000000000001'), '00000000-0000-4000-8000-000000000001'::uuid, 'Creator defaults to the signed-in UID');
select is((select count(*)::integer from public.rooms), 2, 'Creator can discover both room types');
select ok(public.verify_room_access('10000000-0000-4000-8000-000000000002', encode(decode(repeat('44',32),'hex'),'base64')), 'Correct derived auth key verifies');
select ok(not public.verify_room_access('10000000-0000-4000-8000-000000000002', encode(decode(repeat('45',32),'hex'),'base64')), 'Wrong derived auth key is rejected');
select ok(not public.verify_room_access('10000000-0000-4000-8000-000000000002', 'malformed!'), 'Malformed base64 is rejected without an exception');
select ok(not public.verify_room_access('10000000-0000-4000-8000-000000000002', ''), 'Empty proof is rejected');
select ok(not public.verify_room_access('10000000-0000-4000-8000-000000000002', null), 'Missing proof is rejected');
select ok(not public.verify_room_access('10000000-0000-4000-8000-000000000099', encode(decode(repeat('44',32),'hex'),'base64')), 'Missing room does not verify');
select ok(public.verify_room_access('10000000-0000-4000-8000-000000000001', null), 'Public rooms require no password proof');

select throws_ok($sql$
  insert into public.rooms (creator_id, creator_public_key, encrypted_metadata, room_salt, public_metadata_key, mls_group_info)
  values ('00000000-0000-4000-8000-000000000002', encode(decode(repeat('11',32),'hex'),'base64'), 'ciphertext', decode(repeat('22',16),'hex'), decode(repeat('33',32),'hex'), decode('01','hex'));
$sql$, '42501', null, 'Creator spoofing on insert is forbidden');

select throws_ok($sql$
  insert into public.rooms (creator_public_key, is_private, encrypted_metadata, room_salt, mls_group_info)
  values (encode(decode(repeat('11',32),'hex'),'base64'), true, 'ciphertext', decode(repeat('22',16),'hex'), decode('01','hex'));
$sql$, '23514', null, 'Private rooms require a verifier');

select throws_ok($sql$
  insert into public.rooms (creator_public_key, encrypted_metadata, room_salt, public_metadata_key, mls_group_info)
  values (encode(decode(repeat('11',32),'hex'),'base64'), 'ciphertext', decode('01','hex'), decode(repeat('33',32),'hex'), decode('01','hex'));
$sql$, '23514', null, 'Short room salts are rejected');

select throws_ok($sql$
  update public.rooms set creator_id = '00000000-0000-4000-8000-000000000002' where id = '10000000-0000-4000-8000-000000000001';
$sql$, '23514', 'Room identity is immutable', 'Even the creator cannot transfer room ownership');
select throws_ok($sql$
  update public.rooms set creator_public_key = encode(decode(repeat('99',32),'hex'),'base64') where id = '10000000-0000-4000-8000-000000000001';
$sql$, '23514', 'Room identity is immutable', 'Founder identity cannot be replaced');
select lives_ok($sql$
  update public.rooms set encrypted_metadata = 'updated-ciphertext' where id = '10000000-0000-4000-8000-000000000001';
$sql$, 'Creator can update encrypted metadata');

select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000002","role":"authenticated","is_anonymous":true}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000002', true);
select is((select count(*)::integer from public.rooms), 2, 'A second signed-in anonymous user can discover both room types');
select lives_ok($sql$update public.rooms set encrypted_metadata = 'attacker-change' where id = '10000000-0000-4000-8000-000000000001'$sql$, 'Non-owner update is filtered by RLS');
select is((select encrypted_metadata from public.rooms where id = '10000000-0000-4000-8000-000000000001'), 'updated-ciphertext', 'Non-owner changed no metadata');
select lives_ok($sql$delete from public.rooms where id = '10000000-0000-4000-8000-000000000001'$sql$, 'Non-owner delete is filtered by RLS');
select is((select count(*)::integer from public.rooms), 2, 'Non-owner deleted no room');

select set_config('realtime.topic', 'room:10000000-0000-4000-8000-000000000001', true);
select public.register_room_member('10000000-0000-4000-8000-000000000001', encode(decode(repeat('66',32),'hex'),'base64'), 'encrypted-profile', null);
select lives_ok($sql$
  insert into realtime.messages (topic, extension, payload) values ('room:10000000-0000-4000-8000-000000000001','broadcast','{}');
$sql$, 'Authenticated user can broadcast to an existing room topic');
select lives_ok($sql$
  insert into realtime.messages (topic, extension, payload) values ('room:10000000-0000-4000-8000-000000000001','presence','{}');
$sql$, 'Authenticated user can track presence on an existing room topic');
select is((select count(*)::integer from realtime.messages where topic = 'room:10000000-0000-4000-8000-000000000001'), 2, 'Broadcast and presence read permissions are both granted');
select throws_ok($sql$
  insert into realtime.messages (topic, extension, payload) values ('room:10000000-0000-4000-8000-000000000002','broadcast','{}');
$sql$, '42501', null, 'Mismatched row topic cannot bypass the requested channel topic');
select throws_ok($sql$
  insert into realtime.messages (topic, extension, payload) values ('room:10000000-0000-4000-8000-000000000001','persistence','{}');
$sql$, '42501', null, 'Realtime persistence extension is not authorized');
select set_config('realtime.topic', 'room:10000000-0000-4000-8000-000000000099', true);
select is((select count(*)::integer from realtime.messages), 0, 'Unknown topic has no receive permission');
select throws_ok($sql$
  insert into realtime.messages (topic, extension, payload) values ('room:10000000-0000-4000-8000-000000000099','broadcast','{}');
$sql$, '42501', null, 'Unknown topic has no send permission');

select set_config('request.jwt.claims', '{"role":"authenticated"}', true);
select set_config('request.jwt.claim.sub', '', true);
select is((select count(*)::integer from public.rooms), 0, 'An authenticated role without a UID is denied discovery');
select ok(not public.verify_room_access('10000000-0000-4000-8000-000000000001', null), 'RPC requires an actual signed-in UID');

reset role;
set local role anon;
select throws_ok($sql$select * from public.rooms$sql$, '42501', null, 'Unauthenticated API role cannot discover rooms');
select throws_ok($sql$select public.verify_room_access('10000000-0000-4000-8000-000000000001', null)$sql$, '42501', null, 'Unauthenticated API role cannot invoke proof verifier');

reset role;
set local role authenticated;
select set_config('request.jwt.claims', '{"sub":"00000000-0000-4000-8000-000000000001","role":"authenticated","is_anonymous":true}', true);
select set_config('request.jwt.claim.sub', '00000000-0000-4000-8000-000000000001', true);
select lives_ok($sql$delete from public.rooms where id = '10000000-0000-4000-8000-000000000001'$sql$, 'Creator can delete their room');
select is((select count(*)::integer from public.rooms), 1, 'Creator deleted exactly their selected room');

reset role;
select * from finish();
rollback;
