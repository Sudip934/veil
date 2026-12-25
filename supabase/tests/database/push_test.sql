begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,is_anonymous) values
('00000000-0000-4000-8000-000000000021',true),
('00000000-0000-4000-8000-000000000022',true),
('00000000-0000-4000-8000-000000000023',true),
('00000000-0000-4000-8000-000000000024',true);
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
insert into public.rooms(id,creator_public_key,is_private,encrypted_metadata,auth_verifier_hash,room_salt,mls_group_info)
values('10000000-0000-4000-8000-000000000021',encode(decode(repeat('21',32),'hex'),'base64'),true,'ciphertext',
encode(extensions.digest(decode(repeat('44',32),'hex'),'sha256'),'hex'),decode(repeat('22',16),'hex'),decode('01','hex'));
insert into public.rooms(id,creator_public_key,is_private,encrypted_metadata,room_salt,public_metadata_key,mls_group_info)
values('10000000-0000-4000-8000-000000000022',encode(decode(repeat('21',32),'hex'),'base64'),false,'public-ciphertext',
decode(repeat('22',16),'hex'),decode(repeat('33',32),'hex'),decode('01','hex'));
reset role;
insert into public.room_members(room_id,user_id,public_key,status,verified_at)
select r.id,'00000000-0000-4000-8000-000000000022',encode(decode(repeat('22',32),'hex'),'base64'),'active',now() from public.rooms r;
insert into public.room_members(room_id,user_id,public_key,status)
values('10000000-0000-4000-8000-000000000021','00000000-0000-4000-8000-000000000024',encode(decode(repeat('24',32),'hex'),'base64'),'active');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select lives_ok($sql$select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,true,false)$sql$,'User can register their device');
select is((select count(*)::integer from push_devices),1,'User can inspect own push registration');
select throws_ok($sql$select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,true,false,encode(decode(repeat('61',32),'hex'),'base64'),null,null)$sql$,'22023','Invalid notification key bundle','A partial preview key bundle is rejected atomically');
select throws_ok($sql$select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,true,false,encode(decode('01','hex'),'base64'),encode(decode(repeat('22',32),'hex'),'base64'),encode(decode(repeat('62',64),'hex'),'base64'))$sql$,'22023','Invalid notification key bundle','Preview public key must be exactly 32 bytes');
select lives_ok($sql$select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,true,false,encode(decode(repeat('61',32),'hex'),'base64'),encode(decode(repeat('22',32),'hex'),'base64'),encode(decode(repeat('62',64),'hex'),'base64'))$sql$,'Recipient can register a complete bounded key bundle');
select is((select count(*)::integer from get_push_recipient_keys('10000000-0000-4000-8000-000000000022')),0,'Recipient-key lookup excludes the requesting account itself');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
select is((select count(*)::integer from get_push_recipient_keys('10000000-0000-4000-8000-000000000022')),1,'Verified public member can fetch an eligible recipient encryption bundle');
select is((select count(*)::integer from get_push_recipient_keys('10000000-0000-4000-8000-000000000021')),0,'Private servers never expose notification preview targets');
select ok((select bool_and(not (row_to_json(k)::jsonb ? 'token') and not (row_to_json(k)::jsonb ? 'device_token')) from get_push_recipient_keys('10000000-0000-4000-8000-000000000022') k),'Encryption bundle lookup exposes no provider routing token');
select is((select preview_public_key from get_push_recipient_keys('10000000-0000-4000-8000-000000000022')),encode(decode(repeat('61',32),'hex'),'base64'),'Encryption public key is returned without private key material');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,true,false,encode(decode(repeat('61',32),'hex'),'base64'),encode(decode(repeat('99',32),'hex'),'base64'),encode(decode(repeat('62',64),'hex'),'base64'));
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
select is((select count(*)::integer from get_push_recipient_keys('10000000-0000-4000-8000-000000000022')),0,'A registered key bundle cannot impersonate another MLS membership credential');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,true,false,encode(decode(repeat('61',32),'hex'),'base64'),encode(decode(repeat('22',32),'hex'),'base64'),encode(decode(repeat('62',64),'hex'),'base64'));
select throws_ok($sql$update push_devices set enabled=true$sql$,'42501',null,'Direct device updates are denied');
select throws_ok($sql$select claim_message_push('00000000-0000-4000-8000-000000000022','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000001')$sql$,'42501',null,'App clients cannot claim other tokens');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000023',true);
select is((select count(*)::integer from push_devices),0,'Other users cannot read a device token');
select throws_ok($sql$select * from get_push_recipient_keys('10000000-0000-4000-8000-000000000022')$sql$,'42501','Active verified membership required','An outsider cannot fetch public-server notification key bundles');
select throws_ok($sql$select register_push_device('20000000-0000-4000-8000-000000000022','attacker-token-000000000000000000001','ios',true,true,false)$sql$,'42501','Device registration belongs to another account','Registration cannot hijack another device ID');
select throws_ok($sql$select register_push_device('20000000-0000-4000-8000-000000000023','recipient-token-000000000000000000001','ios',true,true,false)$sql$,'42501','Device registration belongs to another account','Registration cannot transfer another token');
set local role service_role;
select is((select count(*)::integer from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000001')),1,'Verified active member receives private push');
select is((select unread_count from push_devices where id='20000000-0000-4000-8000-000000000022'),1,'First push increments count');
select is((select count(*)::integer from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000001')),0,'Repeated message ID cannot duplicate alerts');
select is((select unread_count from push_devices where id='20000000-0000-4000-8000-000000000022'),1,'Duplicate does not increment count');
select ok((select private_room from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000002')),'Privacy comes from the database room');
select ok((select private_room from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000022','30000000-0000-4000-8000-000000000011')),'A mixed summary stays generic while private alerts are pending');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select reset_push_count();
set local role service_role;
select ok(not (select private_room from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000022','30000000-0000-4000-8000-000000000003')),'Public preview is eligible only in a public room');
select throws_ok($sql$select claim_message_push('00000000-0000-4000-8000-000000000023','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000004')$sql$,'42501','Active verified membership required','An outsider cannot send a room push');
select throws_ok($sql$select claim_message_push('00000000-0000-4000-8000-000000000024','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000005')$sql$,'42501','Active verified membership required','An unverified copied credential cannot send push');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',false,true,false);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000021',true);
select is((select count(*)::integer from get_push_recipient_keys('10000000-0000-4000-8000-000000000022')),0,'Disabled devices expose no preview encryption targets');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
set local role service_role;
select is((select count(*)::integer from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000006')),0,'Disabled devices receive no push');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select register_push_device('20000000-0000-4000-8000-000000000022','recipient-token-000000000000000000001','android',true,false,true,encode(decode(repeat('61',32),'hex'),'base64'),encode(decode(repeat('22',32),'hex'),'base64'),encode(decode(repeat('62',64),'hex'),'base64'));
set local role service_role;
select ok((select lock_enabled and not allow_preview from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000022','30000000-0000-4000-8000-000000000007')),'Device privacy preferences accompany every target');
reset role;
update room_members set status='left' where user_id='00000000-0000-4000-8000-000000000022';
set local role service_role;
select is((select count(*)::integer from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000008')),0,'Leaving stops future push claims');
reset role;
update room_members set status='active' where user_id='00000000-0000-4000-8000-000000000022';
insert into room_bans(room_id,public_key) values('10000000-0000-4000-8000-000000000021',encode(decode(repeat('22',32),'hex'),'base64'));
set local role service_role;
select is((select count(*)::integer from claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000021','30000000-0000-4000-8000-000000000009')),0,'Key bans override a stale active recipient row');
reset role;
update push_rate_limits set requests=60,window_start=now() where user_id='00000000-0000-4000-8000-000000000021';
set local role service_role;
select throws_ok($sql$select claim_message_push('00000000-0000-4000-8000-000000000021','10000000-0000-4000-8000-000000000022','30000000-0000-4000-8000-000000000010')$sql$,'54000','Push rate limit reached','Sender push rate is limited atomically');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000022',true);
select reset_push_count();
select is((select unread_count from push_devices),0,'Opening app can reset its own new-message count');
select remove_push_device('20000000-0000-4000-8000-000000000022');
select is((select count(*)::integer from push_devices),0,'Opt-out removes device routing');
reset role;
select * from finish();
rollback;
