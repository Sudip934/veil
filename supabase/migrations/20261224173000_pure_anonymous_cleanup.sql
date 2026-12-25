-- Veil 3.0: Pure anonymous passphrase-only messenger cleanup.
-- Wipes test accounts, drops unused v1 server/room/push tables & RPCs,
-- removes email search from find_user(), and enforces permanent-user JWT checks
-- on every RLS policy, Realtime channel, Storage policy, and RPC.
begin;

drop policy if exists rooms_realtime_receive on realtime.messages;
drop policy if exists rooms_realtime_send on realtime.messages;

drop table if exists public.room_account_bans cascade;
drop table if exists public.room_bans cascade;
drop table if exists public.room_members cascade;
drop table if exists public.rooms cascade;
drop table if exists public.push_events cascade;
drop table if exists public.push_rate_limits cascade;
drop table if exists public.push_devices cascade;

drop function if exists public.can_use_room_channel(text) cascade;
drop function if exists public.is_room_owner(uuid) cascade;
drop function if exists public.verify_room_access(uuid, text) cascade;
drop function if exists public.register_room_member(uuid, text, text, text) cascade;
drop function if exists public.approve_room_member(uuid, uuid, text, uuid) cascade;
drop function if exists public.moderate_room_member(uuid, uuid, boolean) cascade;
drop function if exists public.moderate_room_device(uuid, uuid, text, boolean) cascade;
drop function if exists public.unban_room_member(uuid, uuid) cascade;
drop function if exists public.leave_room(uuid) cascade;
drop function if exists public.leave_room_device(uuid, text) cascade;
drop function if exists public.register_push_device(uuid, text, text, boolean, boolean, boolean, text, text, text) cascade;
drop function if exists public.remove_push_device(uuid) cascade;
drop function if exists public.reset_push_count() cascade;
drop function if exists public.get_push_recipient_keys(uuid) cascade;

create or replace function public.is_permanent_user()
returns boolean
language sql
stable
set search_path = ''
as $$
  select (select auth.uid()) is not null
     and coalesce(((select auth.jwt())->>'is_anonymous')::boolean, false) = false;
$$;
revoke all on function public.is_permanent_user() from public, anon;
grant execute on function public.is_permanent_user() to authenticated;

create or replace function public.check_username_available(p_username text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_clean text;
begin
  if not public.is_permanent_user() then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  v_clean := lower(trim(coalesce(p_username, '')));
  if v_clean !~ '^[a-z][a-z0-9_]{2,23}$' then
    return false;
  end if;
  return not exists (
    select 1 from public.user_profiles
    where username = v_clean and user_id <> (select auth.uid())
  );
end;
$$;
revoke all on function public.check_username_available(text) from public, anon;
grant execute on function public.check_username_available(text) to authenticated;

create or replace function public.claim_or_update_username(p_username text, p_public_key text)
returns table(user_id uuid, username text, public_key text, username_updated_at timestamptz)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_clean text := lower(trim(coalesce(p_username, '')));
  v_existing public.user_profiles%rowtype;
  v_next_allowed timestamptz;
begin
  if not public.is_permanent_user() then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  if v_clean !~ '^[a-z][a-z0-9_]{2,23}$' then
    raise exception using errcode = '22023', message = 'Use 3 to 24 lowercase letters, numbers, or underscores, starting with a letter';
  end if;

  select * into v_existing from public.user_profiles p where p.user_id = v_uid for update;
  if not found then
    begin
      insert into public.user_profiles(user_id, username, public_key, username_updated_at)
      values (v_uid, v_clean, p_public_key, now())
      returning * into v_existing;
    exception when unique_violation then
      raise exception using errcode = '23505', message = 'That username is already picked';
    end;
  else
    if v_existing.username <> v_clean then
      v_next_allowed := v_existing.username_updated_at + interval '30 days';
      if v_next_allowed > now() then
        raise exception using errcode = '42501',
          message = 'You can change your username again on ' || to_char(v_next_allowed at time zone 'UTC', 'Mon DD, YYYY');
      end if;
      begin
        update public.user_profiles p
        set username = v_clean, public_key = p_public_key, username_updated_at = now()
        where p.user_id = v_uid
        returning * into v_existing;
      exception when unique_violation then
        raise exception using errcode = '23505', message = 'That username is already picked';
      end;
    elsif v_existing.public_key <> p_public_key then
      update public.user_profiles p
      set public_key = p_public_key
      where p.user_id = v_uid
      returning * into v_existing;
    end if;
  end if;

  return query select v_existing.user_id, v_existing.username, v_existing.public_key, v_existing.username_updated_at;
end;
$$;
revoke all on function public.claim_or_update_username(text, text) from public, anon;
grant execute on function public.claim_or_update_username(text, text) to authenticated;

create or replace function public.find_user(p_query text)
returns table(user_id uuid, username text, public_key text)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_clean text := lower(trim(coalesce(p_query, '')));
begin
  if not public.is_permanent_user() then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  if v_clean !~ '^[a-z][a-z0-9_]{2,23}$' then
    return;
  end if;
  return query
    select p.user_id, p.username, p.public_key
    from public.user_profiles p
    where p.username = v_clean and p.user_id <> v_uid
    limit 1;
end;
$$;
revoke all on function public.find_user(text) from public, anon;
grant execute on function public.find_user(text) to authenticated;

create or replace function public.publish_key_packages(p_public_key text, p_packages text[])
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_pkg text;
  v_count integer;
begin
  if not public.is_permanent_user() then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  if coalesce(array_length(p_packages, 1), 0) > 16 then
    raise exception using errcode = '22023', message = 'Too many key packages';
  end if;
  delete from public.user_key_packages where user_id = v_uid and public_key <> p_public_key;
  foreach v_pkg in array coalesce(p_packages, array[]::text[]) loop
    insert into public.user_key_packages(user_id, public_key, key_package)
    values (v_uid, p_public_key, v_pkg);
  end loop;
  delete from public.user_key_packages
  where id in (
    select id from public.user_key_packages
    where user_id = v_uid
    order by created_at desc
    offset 20
  );
  select count(*)::integer into v_count from public.user_key_packages where user_id = v_uid;
  return v_count;
end;
$$;
revoke all on function public.publish_key_packages(text, text[]) from public, anon;
grant execute on function public.publish_key_packages(text, text[]) to authenticated;

create or replace function public.count_my_key_packages(p_public_key text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when public.is_permanent_user() then (
      select count(*)::integer from public.user_key_packages
      where user_id = (select auth.uid()) and public_key = p_public_key
    )
    else 0
  end;
$$;
revoke all on function public.count_my_key_packages(text) from public, anon;
grant execute on function public.count_my_key_packages(text) to authenticated;

create or replace function public.claim_peer_key_package(p_peer_id uuid)
returns table(public_key text, key_package text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_row public.user_key_packages%rowtype;
begin
  if not public.is_permanent_user() then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  if p_peer_id = v_uid then
    raise exception using errcode = '22023', message = 'Cannot message yourself';
  end if;
  select * into v_row
  from public.user_key_packages
  where user_id = p_peer_id
  order by created_at asc
  limit 1
  for update skip locked;
  if not found then
    return;
  end if;
  delete from public.user_key_packages where id = v_row.id;
  return query select v_row.public_key, v_row.key_package;
end;
$$;
revoke all on function public.claim_peer_key_package(uuid) from public, anon;
grant execute on function public.claim_peer_key_package(uuid) to authenticated;

create or replace function public.get_or_create_dm(p_peer_id uuid)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_a uuid;
  v_b uuid;
  v_id uuid;
begin
  if not public.is_permanent_user() then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  if p_peer_id is null or p_peer_id = v_uid then
    raise exception using errcode = '22023', message = 'Invalid contact';
  end if;
  if not exists (select 1 from public.user_profiles where user_id = p_peer_id) then
    raise exception using errcode = 'P0002', message = 'User not found';
  end if;
  if v_uid < p_peer_id then
    v_a := v_uid; v_b := p_peer_id;
  else
    v_a := p_peer_id; v_b := v_uid;
  end if;
  insert into public.dm_conversations(user_a, user_b)
  values (v_a, v_b)
  on conflict (user_a, user_b) do nothing;
  select id into v_id from public.dm_conversations where user_a = v_a and user_b = v_b;
  return v_id;
end;
$$;
revoke all on function public.get_or_create_dm(uuid) from public, anon;
grant execute on function public.get_or_create_dm(uuid) to authenticated;

create or replace function public.can_use_dm_channel(p_topic text)
returns boolean
language sql
stable
security invoker
set search_path = ''
as $$
  select (select (auth.jwt()->>'is_anonymous')::boolean) is false and exists (
    select 1 from public.dm_conversations c
    where 'dm:' || c.id::text = p_topic
      and (select auth.uid()) in (c.user_a, c.user_b)
  );
$$;
revoke all on function public.can_use_dm_channel(text) from public, anon;
grant execute on function public.can_use_dm_channel(text) to authenticated;

drop policy if exists user_key_packages_no_direct_access on public.user_key_packages;
create policy user_key_packages_no_direct_access
  on public.user_key_packages for all to authenticated
  using ((select (auth.jwt()->>'is_anonymous')::boolean) is false and false)
  with check (false);

drop policy if exists contacts_owner_read on public.contacts;
create policy contacts_owner_read on public.contacts for select to authenticated
  using ((select (auth.jwt()->>'is_anonymous')::boolean) is false and owner_id = (select auth.uid()));

drop policy if exists contacts_owner_insert on public.contacts;
create policy contacts_owner_insert on public.contacts for insert to authenticated
  with check ((select (auth.jwt()->>'is_anonymous')::boolean) is false and owner_id = (select auth.uid()) and contact_user_id <> (select auth.uid()));

drop policy if exists contacts_owner_delete on public.contacts;
create policy contacts_owner_delete on public.contacts for delete to authenticated
  using ((select (auth.jwt()->>'is_anonymous')::boolean) is false and owner_id = (select auth.uid()));

drop policy if exists dm_conversations_participant_read on public.dm_conversations;
create policy dm_conversations_participant_read on public.dm_conversations for select to authenticated
  using ((select (auth.jwt()->>'is_anonymous')::boolean) is false and (select auth.uid()) in (user_a, user_b));

drop policy if exists user_profiles_scoped_read on public.user_profiles;
create policy user_profiles_scoped_read on public.user_profiles for select to authenticated
  using (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false and (
      user_id = (select auth.uid())
      or exists (
        select 1 from public.contacts c
        where c.owner_id = (select auth.uid()) and c.contact_user_id = user_profiles.user_id
      )
      or exists (
        select 1 from public.dm_conversations d
        where (d.user_a = (select auth.uid()) and d.user_b = user_profiles.user_id)
           or (d.user_b = (select auth.uid()) and d.user_a = user_profiles.user_id)
      )
    )
  );

drop policy if exists dm_envelopes_recipient_read on public.dm_envelopes;
create policy dm_envelopes_recipient_read on public.dm_envelopes for select to authenticated
  using ((select (auth.jwt()->>'is_anonymous')::boolean) is false and recipient_id = (select auth.uid()));

drop policy if exists dm_envelopes_recipient_delete on public.dm_envelopes;
create policy dm_envelopes_recipient_delete on public.dm_envelopes for delete to authenticated
  using ((select (auth.jwt()->>'is_anonymous')::boolean) is false and recipient_id = (select auth.uid()));

drop policy if exists dm_envelopes_sender_insert on public.dm_envelopes;
create policy dm_envelopes_sender_insert on public.dm_envelopes for insert to authenticated
  with check (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false
    and sender_id = (select auth.uid())
    and exists (
      select 1 from public.dm_conversations d
      where d.id = dm_envelopes.conversation_id
        and ((d.user_a = sender_id and d.user_b = recipient_id)
          or (d.user_b = sender_id and d.user_a = recipient_id))
    )
  );

drop policy if exists dm_realtime_receive on realtime.messages;
create policy dm_realtime_receive on realtime.messages for select to authenticated
  using (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false
    and extension in ('broadcast', 'presence')
    and topic = (select realtime.topic())
    and public.can_use_dm_channel((select realtime.topic()))
  );

drop policy if exists dm_realtime_send on realtime.messages;
create policy dm_realtime_send on realtime.messages for insert to authenticated
  with check (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false
    and extension in ('broadcast', 'presence')
    and topic = (select realtime.topic())
    and public.can_use_dm_channel((select realtime.topic()))
  );

drop policy if exists encrypted_media_participant_select on storage.objects;
create policy encrypted_media_participant_select on storage.objects for select to authenticated
  using (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false
    and bucket_id = 'encrypted-media'
    and exists (
      select 1 from public.dm_conversations c
      where c.id::text = (storage.foldername(name))[1]
        and (select auth.uid()) in (c.user_a, c.user_b)
    )
  );

drop policy if exists encrypted_media_participant_insert on storage.objects;
create policy encrypted_media_participant_insert on storage.objects for insert to authenticated
  with check (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false
    and bucket_id = 'encrypted-media'
    and exists (
      select 1 from public.dm_conversations c
      where c.id::text = (storage.foldername(name))[1]
        and (select auth.uid()) in (c.user_a, c.user_b)
    )
  );

drop policy if exists encrypted_media_participant_delete on storage.objects;
create policy encrypted_media_participant_delete on storage.objects for delete to authenticated
  using (
    (select (auth.jwt()->>'is_anonymous')::boolean) is false
    and bucket_id = 'encrypted-media'
    and exists (
      select 1 from public.dm_conversations c
      where c.id::text = (storage.foldername(name))[1]
        and (select auth.uid()) in (c.user_a, c.user_b)
    )
  );

do $$
begin
  if exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'rls_auto_enable') then
    revoke all on function public.rls_auto_enable() from public, anon, authenticated;
  end if;
end $$;

commit;
