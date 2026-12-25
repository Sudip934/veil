-- Device keys are independent; account login is not an encrypted-history backup.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,is_anonymous) values
('00000000-0000-4000-8000-000000000031',false),
('00000000-0000-4000-8000-000000000032',false),
('00000000-0000-4000-8000-000000000033',false),
('00000000-0000-4000-8000-000000000034',false);
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000031',true);
insert into rooms(id,creator_public_key,is_private,encrypted_metadata,room_salt,public_metadata_key,mls_group_info)
values('10000000-0000-4000-8000-000000000031',encode(decode(repeat('31',32),'hex'),'base64'),false,'ciphertext',decode(repeat('41',16),'hex'),decode(repeat('42',32),'hex'),decode('01','hex'));
insert into rooms(id,creator_public_key,is_private,encrypted_metadata,auth_verifier_hash,room_salt,mls_group_info)
values('10000000-0000-4000-8000-000000000032',encode(decode(repeat('31',32),'hex'),'base64'),true,'private-ciphertext',encode(extensions.digest(decode(repeat('44',32),'hex'),'sha256'),'hex'),decode(repeat('41',16),'hex'),decode('01','hex'));
select ok(can_use_room_channel('room:10000000-0000-4000-8000-000000000031'),'Original founder membership remains authorized after migration');
select throws_ok($sql$select register_room_member('10000000-0000-4000-8000-000000000032',encode(decode(repeat('35',32),'hex'),'base64'),'encrypted-other-device',null)$sql$,'42501','Unlock this server with its password first','Creator account on another device cannot bypass a private password');
select lives_ok($sql$select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('35',32),'hex'),'base64'),'encrypted-owner-other-device',null)$sql$,'Creator account may register a second independently keyed device');
select is((select status from room_members where room_id='10000000-0000-4000-8000-000000000031' and public_key=encode(decode(repeat('35',32),'hex'),'base64')),'pending','Second creator device is not automatically an MLS founder');
select leave_room_device('10000000-0000-4000-8000-000000000031',encode(decode(repeat('35',32),'hex'),'base64'));
select is((select status from room_members where room_id='10000000-0000-4000-8000-000000000031' and public_key=encode(decode(repeat('31',32),'hex'),'base64')),'active','Leaving a second creator device preserves the original founder');
select throws_ok($sql$select leave_room_device('10000000-0000-4000-8000-000000000031',encode(decode(repeat('31',32),'hex'),'base64'))$sql$,'23514','The owner must delete the server instead','Original founder cannot orphan its server');

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000032',true);
select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('32',32),'hex'),'base64'),'encrypted-device-one',null);
select lives_ok($sql$select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('33',32),'hex'),'base64'),'encrypted-device-two',null)$sql$,'The same account can register a different device without replacing its first key');
select is((select count(*)::integer from room_members where room_id='10000000-0000-4000-8000-000000000031'),2,'A member sees its own two device rows only');
select is((select count(*)::integer from room_members where status='active'),0,'Account login does not approve either independent device');
select ok((select bool_and(encrypted_profile='') from room_members where room_id='10000000-0000-4000-8000-000000000031'),'Public membership profiles discard reversibly encrypted names even from older clients');
select throws_ok($sql$insert into room_account_bans(room_id,user_id) values('10000000-0000-4000-8000-000000000031',auth.uid())$sql$,'42501',null,'A member cannot write account bans');

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000031',true);
select approve_room_member('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',encode(decode(repeat('32',32),'hex'),'base64'),(select join_nonce from room_members where user_id='00000000-0000-4000-8000-000000000032' and public_key=encode(decode(repeat('32',32),'hex'),'base64')));
select is((select status from room_members where user_id='00000000-0000-4000-8000-000000000032' and public_key=encode(decode(repeat('33',32),'hex'),'base64')),'pending','Approving one nonce/key cannot approve another device on the account');
select approve_room_member('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',encode(decode(repeat('33',32),'hex'),'base64'),(select join_nonce from room_members where user_id='00000000-0000-4000-8000-000000000032' and public_key=encode(decode(repeat('33',32),'hex'),'base64')));
select throws_ok($sql$select moderate_room_member('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',false)$sql$,'23514','Choose a device to remove','An older client cannot accidentally remove an arbitrary same-account device');
select moderate_room_device('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',encode(decode(repeat('32',32),'hex'),'base64'),false);
select is((select status from room_members where user_id='00000000-0000-4000-8000-000000000032' and public_key=encode(decode(repeat('32',32),'hex'),'base64')),'removed','Remove targets the selected device');
select is((select status from room_members where user_id='00000000-0000-4000-8000-000000000032' and public_key=encode(decode(repeat('33',32),'hex'),'base64')),'active','Remove preserves another independently admitted device on the account');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000032',true);
select ok(can_use_room_channel('room:10000000-0000-4000-8000-000000000031'),'An account with another active device retains relay authorization');
select register_push_device('20000000-0000-4000-8000-000000000032','account-device-one-token-00000000001','android',true,false,true,encode(decode(repeat('62',32),'hex'),'base64'),encode(decode(repeat('32',32),'hex'),'base64'),encode(decode(repeat('63',64),'hex'),'base64'));
select register_push_device('20000000-0000-4000-8000-000000000033','account-device-two-token-00000000002','android',true,false,true,encode(decode(repeat('62',32),'hex'),'base64'),encode(decode(repeat('33',32),'hex'),'base64'),encode(decode(repeat('63',64),'hex'),'base64'));
set local role service_role;
select is((select count(*)::integer from claim_message_push('00000000-0000-4000-8000-000000000031','10000000-0000-4000-8000-000000000031','30000000-0000-4000-8000-000000000031')),1,'Generic push targets only an admitted device, not a removed device on the same account');
reset role;
select is((select unread_count from push_devices where id='20000000-0000-4000-8000-000000000032'),0,'A removed device receives no count increment');
set local role authenticated;
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000032',true);
select leave_room_device('10000000-0000-4000-8000-000000000031',encode(decode(repeat('33',32),'hex'),'base64'));
select is((select status from room_members where public_key=encode(decode(repeat('33',32),'hex'),'base64')),'left','Leave targets this device key');
select ok(not can_use_room_channel('room:10000000-0000-4000-8000-000000000031'),'No relay authorization remains when every account device has left or been removed');
select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('33',32),'hex'),'base64'),'encrypted-device-two',null);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000031',true);
select approve_room_member('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',encode(decode(repeat('33',32),'hex'),'base64'),(select join_nonce from room_members where user_id='00000000-0000-4000-8000-000000000032' and public_key=encode(decode(repeat('33',32),'hex'),'base64')));
select moderate_room_device('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',encode(decode(repeat('33',32),'hex'),'base64'),true);
select is((select count(*)::integer from room_account_bans where user_id='00000000-0000-4000-8000-000000000032'),1,'Ban persists for the entire account');
select is((select count(*)::integer from room_members where user_id='00000000-0000-4000-8000-000000000032' and status='banned'),2,'Ban revokes both verified device keys');
select is((select count(*)::integer from room_bans where room_id='10000000-0000-4000-8000-000000000031'),2,'Only possession-verified device keys enter the key ban list');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000032',true);
select throws_ok($sql$select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('34',32),'hex'),'base64'),'encrypted-new-device',null)$sql$,'42501','You are banned from this server','A banned account cannot evade its ban with a fresh device key');
select ok(not can_use_room_channel('room:10000000-0000-4000-8000-000000000031'),'An account ban revokes relay access');
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000033',true);
select throws_ok($sql$select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('33',32),'hex'),'base64'),'encrypted-copied-device',null)$sql$,'42501','You are banned from this server','A verified banned credential cannot bypass the ban through a different account');
select throws_ok($sql$select moderate_room_device('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032',encode(decode(repeat('33',32),'hex'),'base64'),false)$sql$,'42501','Only the server owner can moderate','A member cannot invoke device moderation');

select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000034',true);
select register_room_member('10000000-0000-4000-8000-000000000031',encode(decode(repeat('31',32),'hex'),'base64'),'copied-unverified-founder-key',null);
select set_config('request.jwt.claim.sub','00000000-0000-4000-8000-000000000031',true);
select moderate_room_device('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000034',encode(decode(repeat('31',32),'hex'),'base64'),true);
select ok(not exists(select 1 from room_bans where public_key=encode(decode(repeat('31',32),'hex'),'base64')),'A copied founder key in an unverified request cannot poison the founder key');
select ok(can_use_room_channel('room:10000000-0000-4000-8000-000000000031'),'The original founder remains authorized after a copied-key account ban');
select unban_room_member('10000000-0000-4000-8000-000000000031','00000000-0000-4000-8000-000000000032');
select is((select count(*)::integer from room_account_bans where user_id='00000000-0000-4000-8000-000000000032'),0,'Unban removes this account restriction');
select is((select count(*)::integer from room_members where user_id='00000000-0000-4000-8000-000000000032' and status='removed'),2,'Unban requires new signed admission for every previous device');
select is((select count(*)::integer from room_account_bans where user_id='00000000-0000-4000-8000-000000000034'),1,'Unbanning one account does not unban another');
reset role;
select * from finish();
rollback;
