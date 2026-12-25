-- Persistent membership and moderation. Apply after 20261126000000_rooms.sql.
-- Names remain inside client-encrypted profiles. No messages are stored here.
begin;

create table public.room_members (
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  public_key text not null,
  encrypted_profile text not null default '',
  join_nonce uuid not null default gen_random_uuid(),
  status text not null default 'pending' check (status in ('pending','active','left','removed','banned')),
  joined_at timestamptz not null default now(),
  verified_at timestamptz,
  primary key (room_id, user_id),
  constraint member_key_shape check (
    octet_length(decode(public_key,'base64')) = 32
    and public_key = encode(decode(public_key,'base64'),'base64')
  ),
  constraint profile_size check (octet_length(encrypted_profile) <= 8192)
);
create index room_members_key on public.room_members(room_id,public_key);
create table public.room_bans (
  room_id uuid not null references public.rooms(id) on delete cascade,
  public_key text not null,
  created_at timestamptz not null default now(),
  primary key (room_id,public_key)
);
alter table public.room_members enable row level security;
alter table public.room_bans enable row level security;
revoke all on public.room_members, public.room_bans from public,anon,authenticated;
grant select on public.room_members,public.room_bans to authenticated;

-- SECURITY DEFINER helpers avoid recursive membership policies. Fixed search path.
create function public.is_room_owner(p_room uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists(select 1 from public.rooms where id=p_room and creator_id=(select auth.uid()));
$$;
revoke all on function public.is_room_owner(uuid) from public,anon;
grant execute on function public.is_room_owner(uuid) to authenticated;
create policy room_members_read on public.room_members for select to authenticated
using (user_id=(select auth.uid()) or public.is_room_owner(room_id));
create policy room_bans_read on public.room_bans for select to authenticated
using (public.is_room_owner(room_id) or exists (
  select 1 from public.room_members m where m.room_id=room_bans.room_id
  and m.user_id=(select auth.uid()) and m.public_key=room_bans.public_key
));

-- Owner memberships are trusted by the room's immutable creator UID/key.
insert into public.room_members(room_id,user_id,public_key,status,verified_at)
select id,creator_id,creator_public_key,'active',now() from public.rooms;
create function public.add_room_owner_membership() returns trigger
language plpgsql security definer set search_path='' as $$
begin
  insert into public.room_members(room_id,user_id,public_key,status,verified_at)
  values(new.id,new.creator_id,new.creator_public_key,'active',now());
  return new;
end;
$$;
revoke all on function public.add_room_owner_membership() from public,anon,authenticated;
create trigger rooms_owner_membership after insert on public.rooms
for each row execute function public.add_room_owner_membership();

-- Registration is not MLS admission. The founder must verify the signed join
-- containing this nonce, UID, room and key before invoking approve_room_member.
-- A copied public key in a pending row grants no ability to produce its signature.
create function public.register_room_member(p_room_id uuid,p_public_key text,p_encrypted_profile text,p_auth_key text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare r public.rooms%rowtype; m public.room_members%rowtype; n uuid;
begin
  if auth.uid() is null then raise exception using errcode='42501',message='Sign in first'; end if;
  select * into r from public.rooms where id=p_room_id for update;
  if not found then raise exception using errcode='P0002',message='Server no longer exists'; end if;
  select * into m from public.room_members where room_id=p_room_id and user_id=auth.uid();
  if exists(select 1 from public.room_bans where room_id=p_room_id and public_key=p_public_key)
     or m.status='banned' then
    raise exception using errcode='42501',message='You are banned from this server';
  end if;
  if r.creator_id=auth.uid() then
    if p_public_key<>r.creator_public_key then raise exception using errcode='42501',message='Owner identity mismatch'; end if;
  elsif r.is_private and not (m.status='active' and m.public_key=p_public_key and m.verified_at is not null) then
    if not public.verify_room_access(p_room_id,p_auth_key) then
      raise exception using errcode='42501',message='Unlock this server with its password first';
    end if;
  end if;
  if m.public_key is not null and m.public_key<>p_public_key then
    raise exception using errcode='42501',message='Membership is bound to this device identity';
  end if;
  n=gen_random_uuid();
  insert into public.room_members(room_id,user_id,public_key,encrypted_profile,join_nonce,status,verified_at)
  values(p_room_id,auth.uid(),p_public_key,p_encrypted_profile,n,
    case when r.creator_id=auth.uid() or m.status='active' then 'active' else 'pending' end,
    case when r.creator_id=auth.uid() then now() else m.verified_at end)
  on conflict(room_id,user_id) do update set encrypted_profile=excluded.encrypted_profile,
    join_nonce=excluded.join_nonce,status=excluded.status;
  return n;
end;
$$;
revoke all on function public.register_room_member(uuid,text,text,text) from public,anon;
grant execute on function public.register_room_member(uuid,text,text,text) to authenticated;

create function public.approve_room_member(p_room_id uuid,p_user_id uuid,p_public_key text,p_nonce uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform 1 from public.rooms where id=p_room_id and creator_id=auth.uid() for update;
  if not found then raise exception using errcode='42501',message='Only the server owner can admit members'; end if;
  if exists(select 1 from public.room_bans where room_id=p_room_id and public_key=p_public_key) then
    raise exception using errcode='42501',message='Member is banned';
  end if;
  update public.room_members set status='active',verified_at=now()
  where room_id=p_room_id and user_id=p_user_id and public_key=p_public_key
    and join_nonce=p_nonce and status in ('pending','active');
  if not found then raise exception using errcode='42501',message='Join registration changed'; end if;
end;
$$;
revoke all on function public.approve_room_member(uuid,uuid,text,uuid) from public,anon;
grant execute on function public.approve_room_member(uuid,uuid,text,uuid) to authenticated;

create function public.moderate_room_member(p_room_id uuid,p_user_id uuid,p_ban boolean)
returns void language plpgsql security definer set search_path='' as $$
declare k text; owner_uid uuid; verified timestamptz;
begin
  select creator_id into owner_uid from public.rooms where id=p_room_id and creator_id=auth.uid() for update;
  if not found then raise exception using errcode='42501',message='Only the server owner can moderate'; end if;
  if p_user_id=owner_uid then raise exception using errcode='23514',message='The owner cannot be removed'; end if;
  select public_key,verified_at into k,verified from public.room_members where room_id=p_room_id and user_id=p_user_id;
  if not found then raise exception using errcode='P0002',message='Member no longer exists'; end if;
  -- Pending rows can contain someone else's copied public key. Reject/ban that
  -- auth UID only until the founder has verified its proof of key possession.
  if verified is null then
    update public.room_members set status=case when p_ban then 'banned' else 'removed' end
    where room_id=p_room_id and user_id=p_user_id;
    return;
  end if;
  if k=(select creator_public_key from public.rooms where id=p_room_id) then
    raise exception using errcode='23514',message='The owner cannot be removed';
  end if;
  if p_ban then insert into public.room_bans(room_id,public_key) values(p_room_id,k) on conflict do nothing; end if;
  -- Remove all copies of a credential, including a second anonymous account.
  update public.room_members set status=case when p_ban then 'banned' else 'removed' end
  where room_id=p_room_id and (user_id=p_user_id or public_key=k);
end;
$$;
revoke all on function public.moderate_room_member(uuid,uuid,boolean) from public,anon;
grant execute on function public.moderate_room_member(uuid,uuid,boolean) to authenticated;
create function public.unban_room_member(p_room_id uuid,p_user_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare k text; verified timestamptz;
begin
  perform 1 from public.rooms where id=p_room_id and creator_id=auth.uid() for update;
  if not found then raise exception using errcode='42501',message='Only the server owner can unban'; end if;
  select public_key,verified_at into k,verified from public.room_members where room_id=p_room_id and user_id=p_user_id;
  if verified is null then
    update public.room_members set status='removed' where room_id=p_room_id and user_id=p_user_id and status='banned';
    return;
  end if;
  delete from public.room_bans where room_id=p_room_id and public_key=k;
  update public.room_members set status='removed' where room_id=p_room_id and public_key=k and status='banned';
end;
$$;
revoke all on function public.unban_room_member(uuid,uuid) from public,anon;
grant execute on function public.unban_room_member(uuid,uuid) to authenticated;
create function public.leave_room(p_room_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform 1 from public.rooms where id=p_room_id for update;
  if public.is_room_owner(p_room_id) then raise exception using errcode='23514',message='The owner must delete the server instead'; end if;
  update public.room_members set status='left' where room_id=p_room_id and user_id=auth.uid() and status in ('pending','active');
end;
$$;
revoke all on function public.leave_room(uuid) from public,anon;
grant execute on function public.leave_room(uuid) to authenticated;

create function public.can_use_room_channel(p_topic text) returns boolean
language sql stable security definer set search_path='' as $$
  select auth.uid() is not null and exists (
    select 1 from public.room_members m where 'room:'||m.room_id::text=p_topic
      and m.user_id=auth.uid() and m.status in ('pending','active')
      and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)
  );
$$;
revoke all on function public.can_use_room_channel(text) from public,anon;
grant execute on function public.can_use_room_channel(text) to authenticated;
drop policy rooms_realtime_receive on realtime.messages;
drop policy rooms_realtime_send on realtime.messages;
create policy rooms_realtime_receive on realtime.messages for select to authenticated
using (extension in ('broadcast','presence') and topic=(select realtime.topic()) and public.can_use_room_channel((select realtime.topic())));
create policy rooms_realtime_send on realtime.messages for insert to authenticated
with check (extension in ('broadcast','presence') and topic=(select realtime.topic()) and public.can_use_room_channel((select realtime.topic())));

-- Visibility/password changes require an explicit rekey design; metadata edits
-- cannot silently turn an existing private room into a publicly decryptable one.
create or replace function public.enforce_room_identity() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  if new.id is distinct from old.id or new.creator_id is distinct from old.creator_id
    or new.creator_public_key is distinct from old.creator_public_key or new.created_at is distinct from old.created_at
    or new.is_private is distinct from old.is_private or new.auth_verifier_hash is distinct from old.auth_verifier_hash
    or new.room_salt is distinct from old.room_salt or new.public_metadata_key is distinct from old.public_metadata_key then
    raise exception using errcode='23514',message='Room identity is immutable';
  end if;
  return new;
end;
$$;
commit;
