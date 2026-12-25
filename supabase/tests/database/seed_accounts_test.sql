-- GoTrue API integration still needs a hosted/local Supabase test. These tests
-- exercise the database guards against password reset and alternate identities.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,is_anonymous,email,encrypted_password,raw_app_meta_data) values
('00000000-0000-4000-8000-000000000101',true,null,null,'{}'),
('00000000-0000-4000-8000-000000000102',false,'normal@example.com','fixture-hash','{}');

select lives_ok($sql$
update auth.users set email='v1.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@seed.veil.invalid',
encrypted_password='derived-password-hash-fixture',is_anonymous=false,
raw_app_meta_data='{"veil_auth_method":"phrase"}'
where id='00000000-0000-4000-8000-000000000101'
$sql$,'Anonymous account can be sealed into phrase method without changing its UID');
select is((select count(*)::integer from auth.users where id='00000000-0000-4000-8000-000000000101' and not is_anonymous),1,'Conversion preserves the anonymous UID');
select lives_ok($sql$
insert into auth.identities(id,user_id,provider_id,provider,identity_data) values
('10000000-0000-4000-8000-000000000101','00000000-0000-4000-8000-000000000101','00000000-0000-4000-8000-000000000101','email',
'{"sub":"00000000-0000-4000-8000-000000000101","email":"v1.aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@seed.veil.invalid"}')
$sql$,'GoTrue can attach the canonical email identity during phrase conversion');
select throws_ok($sql$update auth.users set encrypted_password='reset-hash' where id='00000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase account credentials cannot be reset or changed','No phrase password reset');
select throws_ok($sql$update auth.users set email='recoverable@example.com' where id='00000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase account credentials cannot be reset or changed','No phrase email recovery replacement');
select throws_ok($sql$update auth.users set phone='15555550100' where id='00000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase account credentials cannot be reset or changed','No phone recovery fallback');
select throws_ok($sql$update auth.users set is_anonymous=true where id='00000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase account credentials cannot be reset or changed','Cannot reopen phrase enrollment by downgrading anonymous flag');
select throws_ok($sql$update auth.users set raw_app_meta_data='{}' where id='00000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase account credentials cannot be reset or changed','Cannot clear the protected phrase marker');
select lives_ok($sql$update auth.users set raw_app_meta_data=raw_app_meta_data||'{"provider":"email","providers":["email"]}'::jsonb where id='00000000-0000-4000-8000-000000000101'$sql$,'Ordinary provider bookkeeping preserving phrase binding is allowed');
select lives_ok($sql$update auth.users set encrypted_password=encrypted_password,email=email where id='00000000-0000-4000-8000-000000000101'$sql$,'Unchanged credential writes do not prevent ordinary Auth bookkeeping');

select throws_ok($sql$
insert into auth.identities(id,user_id,provider_id,provider,identity_data) values
('10000000-0000-4000-8000-000000000103','00000000-0000-4000-8000-000000000101','google-person','google','{"sub":"google-person"}')
$sql$,'42501','Phrase accounts cannot link another login method','No alternate OAuth identity can recover a lost phrase');
select throws_ok($sql$
insert into auth.identities(id,user_id,provider_id,provider,identity_data) values
('10000000-0000-4000-8000-000000000104','00000000-0000-4000-8000-000000000101','other-email','email','{"email":"recoverable@example.com"}')
$sql$,'42501','Phrase accounts cannot link another login method','No second recoverable email identity');
select throws_ok($sql$update auth.identities set provider='google' where id='10000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase accounts cannot link another login method','Cannot transform the canonical identity into OAuth');
select throws_ok($sql$update auth.identities set identity_data='{"email":"recoverable@example.com"}' where id='10000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase accounts cannot link another login method','Cannot change the canonical identity email');
select throws_ok($sql$update auth.identities set user_id='00000000-0000-4000-8000-000000000102' where id='10000000-0000-4000-8000-000000000101'$sql$,'42501','Phrase account identity cannot be moved','Cannot move a sealed identity onto another account');
select lives_ok($sql$update auth.users set email='normal-changed@example.com',encrypted_password='reset-allowed' where id='00000000-0000-4000-8000-000000000102'$sql$,'Normal email accounts retain their password recovery flow');
select lives_ok($sql$
insert into auth.identities(id,user_id,provider_id,provider,identity_data) values
('10000000-0000-4000-8000-000000000105','00000000-0000-4000-8000-000000000102','normal-google','google','{"sub":"normal-google"}')
$sql$,'The guard does not globally disable normal account identity linking');

select lives_ok($sql$
insert into auth.webauthn_credentials(id,user_id,credential_id,public_key) values
('10000000-0000-4000-8000-000000000106','00000000-0000-4000-8000-000000000102',decode('01','hex'),decode('02','hex'))
$sql$,'Normal email accounts can still enroll a passkey');
select throws_ok($sql$
insert into auth.webauthn_credentials(id,user_id,credential_id,public_key) values
('10000000-0000-4000-8000-000000000107','00000000-0000-4000-8000-000000000101',decode('03','hex'),decode('04','hex'))
$sql$,'42501','Phrase accounts cannot add a passkey login','A passkey cannot become a phrase recovery fallback');
select throws_ok($sql$update auth.webauthn_credentials set user_id='00000000-0000-4000-8000-000000000101' where id='10000000-0000-4000-8000-000000000106'$sql$,'42501','Phrase accounts cannot add a passkey login','A preexisting passkey cannot be moved into a phrase account');
insert into auth.users(id,is_anonymous,raw_app_meta_data) values
('00000000-0000-4000-8000-000000000103',true,'{}');
insert into auth.webauthn_credentials(id,user_id,credential_id,public_key) values
('10000000-0000-4000-8000-000000000108','00000000-0000-4000-8000-000000000103',decode('05','hex'),decode('06','hex'));
select throws_ok($sql$
update auth.users set email='v1.baaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa@seed.veil.invalid',
encrypted_password='derived-password-hash-fixture',is_anonymous=false,
raw_app_meta_data='{"veil_auth_method":"phrase"}'
where id='00000000-0000-4000-8000-000000000103'
$sql$,'42501','Phrase accounts require an exclusive phrase login','An account with a preexisting alternate passkey cannot be sealed as phrase only');

set local role anon;
select throws_ok('select public.seed_account_protocol_version()','42501',null,'Unauthenticated callers cannot invoke service-only protocol readiness');
set local role authenticated;
select throws_ok('select public.seed_account_protocol_version()','42501',null,'Authenticated clients cannot invoke service-only protocol readiness');
set local role service_role;
select is(public.seed_account_protocol_version(),1,'Edge service role can verify the immutable credential protocol');
reset role;
select * from finish();
rollback;
