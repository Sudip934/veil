-- Veil 2.0: 1-on-1 E2E encrypted DMs, contacts, unique usernames (30-day cooldown),
-- single-use public MLS KeyPackages, opaque ciphertext relay queue, and private
-- encrypted-media storage bucket. Zero plaintext messages or filenames are stored.
begin;

create table public.user_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique,
  public_key text not null,
  username_updated_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  constraint user_profiles_username_shape check (
    username ~ '^[a-z][a-z0-9_]{2,23}$'
  ),
  constraint user_profiles_key_shape check (
    octet_length(decode(public_key, 'base64')) = 32
    and public_key = encode(decode(public_key, 'base64'), 'base64')
  )
);

alter table public.user_profiles enable row level security;
revoke all on public.user_profiles from public, anon, authenticated;
grant select on public.user_profiles to authenticated;

create table public.contacts (
  owner_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  contact_user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (owner_id, contact_user_id),
  constraint contacts_not_self check (owner_id <> contact_user_id)
);

create index contacts_contact_idx on public.contacts(contact_user_id);
alter table public.contacts enable row level security;
revoke all on public.contacts from public, anon, authenticated;
grant select, insert, delete on public.contacts to authenticated;

create policy contacts_owner_read
  on public.contacts for select to authenticated
  using (owner_id = (select auth.uid()));

create policy contacts_owner_insert
  on public.contacts for insert to authenticated
  with check (owner_id = (select auth.uid()) and contact_user_id <> (select auth.uid()));

create policy contacts_owner_delete
  on public.contacts for delete to authenticated
  using (owner_id = (select auth.uid()));

create table public.dm_conversations (
  id uuid primary key default gen_random_uuid(),
  user_a uuid not null references auth.users(id) on delete cascade,
  user_b uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  constraint dm_conversations_ordered check (user_a < user_b),
  unique (user_a, user_b)
);

create index dm_conversations_user_a_idx on public.dm_conversations(user_a);
create index dm_conversations_user_b_idx on public.dm_conversations(user_b);
alter table public.dm_conversations enable row level security;
revoke all on public.dm_conversations from public, anon, authenticated;
grant select on public.dm_conversations to authenticated;

create policy dm_conversations_participant_read
  on public.dm_conversations for select to authenticated
  using ((select auth.uid()) in (user_a, user_b));

-- Users can only read their own profile, their contacts' profiles, or their DM peers' profiles.
-- Discovery of new users goes exclusively through exact-match find_user().
create policy user_profiles_scoped_read
  on public.user_profiles for select to authenticated
  using (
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
  );

create table public.user_key_packages (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  public_key text not null,
  key_package text not null,
  created_at timestamptz not null default now(),
  constraint ukp_key_shape check (
    octet_length(decode(public_key, 'base64')) = 32
    and public_key = encode(decode(public_key, 'base64'), 'base64')
  ),
  constraint ukp_package_size check (octet_length(key_package) between 32 and 32768)
);

create index user_key_packages_user_created_idx on public.user_key_packages(user_id, created_at);
alter table public.user_key_packages enable row level security;
revoke all on public.user_key_packages from public, anon, authenticated;

create table public.dm_envelopes (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.dm_conversations(id) on delete cascade,
  sender_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  recipient_id uuid not null references auth.users(id) on delete cascade,
  envelope_type text not null check (envelope_type in ('welcome', 'message', 'commit', 'key_reset')),
  ciphertext text not null check (octet_length(ciphertext) between 1 and 262144),
  created_at timestamptz not null default now(),
  constraint dm_envelopes_not_self check (sender_id <> recipient_id)
);

create index dm_envelopes_recipient_created_idx on public.dm_envelopes(recipient_id, created_at);
create index dm_envelopes_conv_created_idx on public.dm_envelopes(conversation_id, created_at);
alter table public.dm_envelopes enable row level security;
revoke all on public.dm_envelopes from public, anon, authenticated;
grant select, insert, delete on public.dm_envelopes to authenticated;

create policy dm_envelopes_recipient_read
  on public.dm_envelopes for select to authenticated
  using (recipient_id = (select auth.uid()));

create policy dm_envelopes_recipient_delete
  on public.dm_envelopes for delete to authenticated
  using (recipient_id = (select auth.uid()));

create policy dm_envelopes_sender_insert
  on public.dm_envelopes for insert to authenticated
  with check (
    sender_id = (select auth.uid())
    and exists (
      select 1 from public.dm_conversations d
      where d.id = dm_envelopes.conversation_id
        and ((d.user_a = sender_id and d.user_b = recipient_id)
          or (d.user_b = sender_id and d.user_a = recipient_id))
    )
  );

-- Check whether a lowercase username (no symbols other than underscore) is available.
create function public.check_username_available(p_username text)
returns boolean
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_clean text;
begin
  if (select auth.uid()) is null then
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

-- Claim initial username or update existing username (30-day cooldown enforced server-side).
create function public.claim_or_update_username(p_username text, p_public_key text)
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
  if v_uid is null then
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

-- Exact-match search by username or email (Gmail). Never returns the matched email address.
create function public.find_user(p_query text)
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
  if v_uid is null then
    raise exception using errcode = '42501', message = 'Sign in first';
  end if;
  if length(v_clean) < 3 or length(v_clean) > 254 then
    return;
  end if;
  if position('@' in v_clean) > 0 then
    return query
      select p.user_id, p.username, p.public_key
      from public.user_profiles p
      join auth.users u on u.id = p.user_id
      where lower(u.email) = v_clean and p.user_id <> v_uid
      limit 1;
  else
    return query
      select p.user_id, p.username, p.public_key
      from public.user_profiles p
      where p.username = v_clean and p.user_id <> v_uid
      limit 1;
  end if;
end;
$$;
revoke all on function public.find_user(text) from public, anon;
grant execute on function public.find_user(text) to authenticated;

-- Publish up to 16 single-use public OpenMLS KeyPackages for offline DM initiation.
create function public.publish_key_packages(p_public_key text, p_packages text[])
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
  if v_uid is null then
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
  -- Keep at most 20 newest packages per user.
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

create function public.count_my_key_packages(p_public_key text)
returns integer
language sql
stable
security definer
set search_path = ''
as $$
  select count(*)::integer from public.user_key_packages
  where user_id = (select auth.uid()) and public_key = p_public_key;
$$;
revoke all on function public.count_my_key_packages(text) from public, anon;
grant execute on function public.count_my_key_packages(text) to authenticated;

-- Atomically claim one single-use KeyPackage for a peer to initiate a 1-on-1 MLS DM.
create function public.claim_peer_key_package(p_peer_id uuid)
returns table(public_key text, key_package text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_uid uuid := (select auth.uid());
  v_row public.user_key_packages%rowtype;
begin
  if v_uid is null then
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
  -- Keep the last package available if only 1 remains? No: KeyPackages are single-use in MLS.
  delete from public.user_key_packages where id = v_row.id;
  return query select v_row.public_key, v_row.key_package;
end;
$$;
revoke all on function public.claim_peer_key_package(uuid) from public, anon;
grant execute on function public.claim_peer_key_package(uuid) to authenticated;

-- Get or create a canonical 1-on-1 DM conversation between auth.uid() and p_peer_id.
create function public.get_or_create_dm(p_peer_id uuid)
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
  if v_uid is null then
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

-- Realtime private channel authorization for dm:<conversation_uuid>.
create function public.can_use_dm_channel(p_topic text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select (select auth.uid()) is not null and exists (
    select 1 from public.dm_conversations c
    where 'dm:' || c.id::text = p_topic
      and (select auth.uid()) in (c.user_a, c.user_b)
  );
$$;
revoke all on function public.can_use_dm_channel(text) from public, anon;
grant execute on function public.can_use_dm_channel(text) to authenticated;

create policy dm_realtime_receive
  on realtime.messages for select to authenticated
  using (
    extension in ('broadcast', 'presence')
    and topic = (select realtime.topic())
    and public.can_use_dm_channel((select realtime.topic()))
  );

create policy dm_realtime_send
  on realtime.messages for insert to authenticated
  with check (
    extension in ('broadcast', 'presence')
    and topic = (select realtime.topic())
    and public.can_use_dm_channel((select realtime.topic()))
  );

-- Private encrypted-media bucket (10 MiB max per opaque ciphertext blob).
insert into storage.buckets (id, name, public, file_size_limit)
values ('encrypted-media', 'encrypted-media', false, 10485760)
on conflict (id) do update set public = false, file_size_limit = 10485760;

create policy encrypted_media_participant_select
  on storage.objects for select to authenticated
  using (
    bucket_id = 'encrypted-media'
    and exists (
      select 1 from public.dm_conversations c
      where c.id::text = (storage.foldername(name))[1]
        and (select auth.uid()) in (c.user_a, c.user_b)
    )
  );

create policy encrypted_media_participant_insert
  on storage.objects for insert to authenticated
  with check (
    bucket_id = 'encrypted-media'
    and exists (
      select 1 from public.dm_conversations c
      where c.id::text = (storage.foldername(name))[1]
        and (select auth.uid()) in (c.user_a, c.user_b)
    )
  );

create policy encrypted_media_participant_delete
  on storage.objects for delete to authenticated
  using (
    bucket_id = 'encrypted-media'
    and exists (
      select 1 from public.dm_conversations c
      where c.id::text = (storage.foldername(name))[1]
        and (select auth.uid()) in (c.user_a, c.user_b)
    )
  );

commit;
