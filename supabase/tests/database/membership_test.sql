-- Run with `supabase test db` on a local project after both migrations.
-- This validates database authorization; Rust tests separately prove MLS removal.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,is_anonymous) values
('00000000-0000-4000-8000-000000000011',true),
('00000000-0000-4000-8000-000000000012',true),
('00000000-0000-4000-8000-000000000013',true);
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000011","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000011',true);
insert into public.rooms(id,creator_public_key,is_private,encrypted_metadata,auth_verifier_hash,room_salt,mls_group_info)
values('10000000-0000-4000-8000-000000000011',encode(decode(repeat('11',32),'hex'),'base64'),true,'encrypted-metadata',
encode(extensions.digest(decode(repeat('44',32),'hex'),'sha256'),'hex'),decode(repeat('22',16),'hex'),decode('01','hex'));
select is((select status from public.room_members where room_id='10000000-0000-4000-8000-000000000011'),'active','Owner membership is created atomically');
select ok(public.can_use_room_channel('room:10000000-0000-4000-8000-000000000011'),'Owner has channel access');
select throws_ok($sql$update public.rooms set is_private=false,auth_verifier_hash=null,public_metadata_key=decode(repeat('33',32),'hex') where id='10000000-0000-4000-8000-000000000011'$sql$,'23514','Room identity is immutable','Metadata edit cannot silently expose a private room');

select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000012","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000012',true);
select ok(not public.can_use_room_channel('room:10000000-0000-4000-8000-000000000011'),'Unregistered account has no relay access');
select throws_ok($sql$select public.register_room_member('10000000-0000-4000-8000-000000000011',encode(decode(repeat('12',32),'hex'),'base64'),'ciphertext-profile',null)$sql$,'42501','Unlock this server with its password first','Private membership needs a password proof');
select lives_ok($sql$select public.register_room_member('10000000-0000-4000-8000-000000000011',encode(decode(repeat('12',32),'hex'),'base64'),'ciphertext-profile',encode(decode(repeat('44',32),'hex'),'base64'))$sql$,'Correct proof registers a pending device');
select is((select status from public.room_members where user_id=auth.uid()),'pending','Registration does not authorize MLS membership');
select is((select count(*)::integer from public.room_members),1,'Member cannot read owner or other private membership rows');
select throws_ok($sql$update public.room_members set status='active' where user_id=auth.uid()$sql$,'42501',null,'Member cannot self-promote with table writes');
select throws_ok($sql$select public.approve_room_member('10000000-0000-4000-8000-000000000011',auth.uid(),encode(decode(repeat('12',32),'hex'),'base64'),(select join_nonce from public.room_members where user_id=auth.uid()))$sql$,'42501','Only the server owner can admit members','Member cannot invoke owner admission');
select throws_ok($sql$select public.moderate_room_member('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000011',true)$sql$,'42501','Only the server owner can moderate','Member cannot ban the owner');

select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000011","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000011',true);
select is((select count(*)::integer from public.room_members),2,'Owner can inspect registered members');
select lives_ok($sql$select public.approve_room_member('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000012',encode(decode(repeat('12',32),'hex'),'base64'),(select join_nonce from public.room_members where user_id='00000000-0000-4000-8000-000000000012'))$sql$,'Owner can approve the current nonce after client verifies its signature');
select lives_ok($sql$select public.moderate_room_member('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000012',true)$sql$,'Owner can ban a verified member');
select is((select count(*)::integer from public.room_bans),1,'Verified key ban persists separately from the auth account');
select throws_ok($sql$select public.leave_room('10000000-0000-4000-8000-000000000011')$sql$,'23514','The owner must delete the server instead','Owner cannot orphan the server');

select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000012","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000012',true);
select ok(not public.can_use_room_channel('room:10000000-0000-4000-8000-000000000011'),'Banned account loses relay authorization');
select throws_ok($sql$select public.register_room_member('10000000-0000-4000-8000-000000000011',encode(decode(repeat('12',32),'hex'),'base64'),'profile',encode(decode(repeat('44',32),'hex'),'base64'))$sql$,'42501','You are banned from this server','Banned user cannot rejoin with the room password');
select lives_ok($sql$select public.leave_room('10000000-0000-4000-8000-000000000011')$sql$,'A leave call cannot clear a ban');
select is((select status from public.room_members where user_id=auth.uid()),'banned','Leaving does not bypass a ban');

select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000013","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000013',true);
select throws_ok($sql$select public.register_room_member('10000000-0000-4000-8000-000000000011',encode(decode(repeat('12',32),'hex'),'base64'),'profile',encode(decode(repeat('44',32),'hex'),'base64'))$sql$,'42501','You are banned from this server','Another auth account cannot reuse a banned device credential');
-- A pending malicious row copies the owner key. Banning that request must not
-- ban the owner credential: possession has not yet been verified.
select public.register_room_member('10000000-0000-4000-8000-000000000011',encode(decode(repeat('11',32),'hex'),'base64'),'profile',encode(decode(repeat('44',32),'hex'),'base64'));
select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000011","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000011',true);
select lives_ok($sql$select public.moderate_room_member('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000013',true)$sql$,'Owner can reject a request containing a copied key');
select ok(public.can_use_room_channel('room:10000000-0000-4000-8000-000000000011'),'Copied key in an unverified request cannot poison the owner ban list');
select public.unban_room_member('10000000-0000-4000-8000-000000000011','00000000-0000-4000-8000-000000000012');
select is((select status from public.room_members where user_id='00000000-0000-4000-8000-000000000012'),'removed','Unbanning requires a new admission and does not silently restore membership');

select set_config('request.jwt.claims','{"sub":"00000000-0000-4000-8000-000000000012","role":"authenticated"}',true);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000012',true);
select public.register_room_member('10000000-0000-4000-8000-000000000011',encode(decode(repeat('12',32),'hex'),'base64'),'profile',encode(decode(repeat('44',32),'hex'),'base64'));
select public.leave_room('10000000-0000-4000-8000-000000000011');
select is((select status from public.room_members where user_id=auth.uid()),'left','Member can leave their server');
select ok(not public.can_use_room_channel('room:10000000-0000-4000-8000-000000000011'),'Leaving removes relay authorization');
reset role;
select * from finish();
rollback;
