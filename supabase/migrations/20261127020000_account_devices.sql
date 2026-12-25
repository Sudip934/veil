-- One account may use independently keyed devices. No private device keys,
-- plaintext names, messages, recovery phrases or MLS state are synchronized.
-- Apply after 20261127010000_push_devices.sql.
begin;

alter table public.room_members drop constraint room_members_pkey;
alter table public.room_members add primary key(room_id,user_id,public_key);

-- Earlier clients encrypted public member names under a public discovery key.
-- Remove those reversible profiles; public display names now travel only in MLS.
update public.room_members m set encrypted_profile=''
from public.rooms r where r.id=m.room_id and not r.is_private;

create table public.room_account_bans (
  room_id uuid not null references public.rooms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(room_id,user_id)
);
alter table public.room_account_bans enable row level security;
revoke all on public.room_account_bans from public,anon,authenticated;
grant select on public.room_account_bans to authenticated;
create policy room_account_bans_read on public.room_account_bans for select to authenticated
using (user_id=(select auth.uid()) or public.is_room_owner(room_id));
insert into public.room_account_bans(room_id,user_id)
select distinct room_id,user_id from public.room_members where status='banned';

create or replace function public.register_room_member(p_room_id uuid,p_public_key text,p_encrypted_profile text,p_auth_key text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare r public.rooms%rowtype; m public.room_members%rowtype; n uuid; founder boolean;
begin
  if auth.uid() is null then raise exception using errcode='42501',message='Sign in first'; end if;
  select * into r from public.rooms where id=p_room_id for update;
  if not found then raise exception using errcode='P0002',message='Server no longer exists'; end if;
  select * into m from public.room_members where room_id=p_room_id and user_id=auth.uid() and public_key=p_public_key;
  if exists(select 1 from public.room_account_bans where room_id=p_room_id and user_id=auth.uid())
     or exists(select 1 from public.room_bans where room_id=p_room_id and public_key=p_public_key)
     or m.status='banned' then
    raise exception using errcode='42501',message='You are banned from this server';
  end if;
  founder=r.creator_id=auth.uid() and r.creator_public_key=p_public_key;
  -- Signing into the creator's account on another device does not recreate its
  -- founder secret or MLS snapshot. That device needs a fresh signed admission.
  if not founder and r.is_private and not (coalesce(m.status='active',false) and m.verified_at is not null) then
    if not public.verify_room_access(p_room_id,p_auth_key) then
      raise exception using errcode='42501',message='Unlock this server with its password first';
    end if;
  end if;
  if m.public_key is null and (select count(*) from public.room_members where room_id=p_room_id and user_id=auth.uid() and status in ('pending','active'))>=10 then
    raise exception using errcode='54000',message='Device membership limit reached';
  end if;
  n=gen_random_uuid();
  insert into public.room_members(room_id,user_id,public_key,encrypted_profile,join_nonce,status,verified_at)
  values(p_room_id,auth.uid(),p_public_key,case when r.is_private then p_encrypted_profile else '' end,n,
    case when founder or m.status='active' then 'active' else 'pending' end,
    case when founder then now() else m.verified_at end)
  on conflict(room_id,user_id,public_key) do update set encrypted_profile=excluded.encrypted_profile,
    join_nonce=excluded.join_nonce,status=excluded.status,verified_at=excluded.verified_at;
  return n;
end;
$$;

create or replace function public.approve_room_member(p_room_id uuid,p_user_id uuid,p_public_key text,p_nonce uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform 1 from public.rooms where id=p_room_id and creator_id=auth.uid() for update;
  if not found then raise exception using errcode='42501',message='Only the server owner can admit members'; end if;
  if exists(select 1 from public.room_account_bans where room_id=p_room_id and user_id=p_user_id)
     or exists(select 1 from public.room_bans where room_id=p_room_id and public_key=p_public_key) then
    raise exception using errcode='42501',message='Member is banned';
  end if;
  update public.room_members set status='active',verified_at=now()
  where room_id=p_room_id and user_id=p_user_id and public_key=p_public_key
    and join_nonce=p_nonce and status in ('pending','active');
  if not found then raise exception using errcode='42501',message='Join registration changed'; end if;
end;
$$;

create function public.moderate_room_device(p_room_id uuid,p_user_id uuid,p_public_key text,p_ban boolean)
returns void language plpgsql security definer set search_path='' as $$
declare r public.rooms%rowtype; m public.room_members%rowtype;
begin
  select * into r from public.rooms where id=p_room_id and creator_id=auth.uid() for update;
  if not found then raise exception using errcode='42501',message='Only the server owner can moderate'; end if;
  select * into m from public.room_members where room_id=p_room_id and user_id=p_user_id and public_key=p_public_key;
  if not found then raise exception using errcode='P0002',message='Member no longer exists'; end if;
  if (p_user_id=r.creator_id and p_public_key=r.creator_public_key)
     or (m.verified_at is not null and p_public_key=r.creator_public_key) then
    raise exception using errcode='23514',message='The owner cannot be removed';
  end if;
  if p_ban then
    if p_user_id=r.creator_id then raise exception using errcode='23514',message='The owner account cannot be banned'; end if;
    insert into public.room_account_bans(room_id,user_id) values(p_room_id,p_user_id) on conflict do nothing;
    -- Only possession-verified keys may enter the shared key ban list. A copied
    -- founder key in an unverified request must never poison that list.
    insert into public.room_bans(room_id,public_key)
    select room_id,public_key from public.room_members
    where room_id=p_room_id and user_id=p_user_id and verified_at is not null and public_key<>r.creator_public_key
    on conflict do nothing;
    update public.room_members set status='banned'
    where room_id=p_room_id and (user_id=p_user_id or public_key in (
      select public_key from public.room_bans where room_id=p_room_id
    ));
  elsif m.verified_at is null then
    update public.room_members set status='removed'
    where room_id=p_room_id and user_id=p_user_id and public_key=p_public_key;
  else
    -- A signing credential is the device identity, even if copied to a second
    -- auth account. Different keys on the same account remain active.
    update public.room_members set status='removed'
    where room_id=p_room_id and public_key=p_public_key;
  end if;
end;
$$;
revoke all on function public.moderate_room_device(uuid,uuid,text,boolean) from public,anon;
grant execute on function public.moderate_room_device(uuid,uuid,text,boolean) to authenticated;

-- Compatibility for earlier clients: refuse an ambiguous per-account removal.
create or replace function public.moderate_room_member(p_room_id uuid,p_user_id uuid,p_ban boolean)
returns void language plpgsql security definer set search_path='' as $$
declare k text;
begin
  if not public.is_room_owner(p_room_id) then raise exception using errcode='42501',message='Only the server owner can moderate'; end if;
  if not p_ban and (select count(*) from public.room_members where room_id=p_room_id and user_id=p_user_id)>1 then
    raise exception using errcode='23514',message='Choose a device to remove';
  end if;
  select public_key into k from public.room_members where room_id=p_room_id and user_id=p_user_id order by verified_at nulls last,joined_at limit 1;
  if k is null then raise exception using errcode='P0002',message='Member no longer exists'; end if;
  perform public.moderate_room_device(p_room_id,p_user_id,k,p_ban);
end;
$$;

create or replace function public.unban_room_member(p_room_id uuid,p_user_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
  perform 1 from public.rooms where id=p_room_id and creator_id=auth.uid() for update;
  if not found then raise exception using errcode='42501',message='Only the server owner can unban'; end if;
  delete from public.room_account_bans where room_id=p_room_id and user_id=p_user_id;
  delete from public.room_bans b where b.room_id=p_room_id and exists (
    select 1 from public.room_members m where m.room_id=b.room_id and m.public_key=b.public_key
      and m.user_id=p_user_id and m.verified_at is not null
  );
  update public.room_members set status='removed'
  where room_id=p_room_id and user_id=p_user_id and status='banned';
end;
$$;

create function public.leave_room_device(p_room_id uuid,p_public_key text)
returns void language plpgsql security definer set search_path='' as $$
declare r public.rooms%rowtype;
begin
  select * into r from public.rooms where id=p_room_id for update;
  if r.creator_id=auth.uid() and r.creator_public_key=p_public_key then
    raise exception using errcode='23514',message='The owner must delete the server instead';
  end if;
  update public.room_members set status='left'
  where room_id=p_room_id and user_id=auth.uid() and public_key=p_public_key and status in ('pending','active');
end;
$$;
revoke all on function public.leave_room_device(uuid,text) from public,anon;
grant execute on function public.leave_room_device(uuid,text) to authenticated;

create or replace function public.can_use_room_channel(p_topic text) returns boolean
language sql stable security definer set search_path='' as $$
  select auth.uid() is not null and exists (
    select 1 from public.room_members m where 'room:'||m.room_id::text=p_topic
      and m.user_id=auth.uid() and m.status in ('pending','active')
      and not exists(select 1 from public.room_account_bans a where a.room_id=m.room_id and a.user_id=m.user_id)
      and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)
  );
$$;

create or replace function public.get_push_recipient_keys(p_room_id uuid)
returns table(device_id uuid,user_id uuid,identity_key text,preview_public_key text,key_signature text)
language plpgsql security definer set search_path='' as $$
declare v_uid uuid := auth.uid();
begin
  if not exists(select 1 from public.room_members m where m.room_id=p_room_id
    and m.user_id=v_uid and m.status='active' and m.verified_at is not null
    and not exists(select 1 from public.room_account_bans a where a.room_id=m.room_id and a.user_id=m.user_id)
    and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)) then
    raise exception using errcode='42501',message='Active verified membership required';
  end if;
  return query select d.id,d.user_id,d.identity_key,d.preview_public_key,d.key_signature
    from public.push_devices d join public.room_members m on m.user_id=d.user_id and m.public_key=d.identity_key
    join public.rooms r on r.id=m.room_id
    where m.room_id=p_room_id and not r.is_private and m.status='active' and m.verified_at is not null
      and d.enabled and d.public_previews and not d.app_lock_enabled and d.user_id<>v_uid
      and d.preview_public_key is not null and d.key_signature is not null
      and not exists(select 1 from public.room_account_bans a where a.room_id=m.room_id and a.user_id=m.user_id)
      and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)
    limit 500;
end;
$$;

create or replace function public.claim_message_push(p_sender_id uuid,p_room_id uuid,p_message_id uuid)
returns table(device_id uuid,device_token text,new_count integer,private_room boolean,
  allow_preview boolean,lock_enabled boolean)
language plpgsql security definer set search_path='' as $$
declare v_private boolean; v_count integer; v_inserted integer;
begin
  select r.is_private into v_private from public.rooms r
  join public.room_members m on m.room_id=r.id and m.user_id=p_sender_id
  where r.id=p_room_id and m.status='active' and m.verified_at is not null
    and not exists(select 1 from public.room_account_bans a where a.room_id=m.room_id and a.user_id=m.user_id)
    and not exists(select 1 from public.room_bans b where b.room_id=r.id and b.public_key=m.public_key)
  limit 1;
  if not found then raise exception using errcode='42501',message='Active verified membership required'; end if;
  insert into public.push_events(room_id,message_id,sender_id) values(p_room_id,p_message_id,p_sender_id)
    on conflict do nothing;
  get diagnostics v_inserted=row_count;
  if v_inserted=0 then return; end if;
  insert into public.push_rate_limits(user_id,window_start,requests) values(p_sender_id,now(),1)
  on conflict(user_id) do update set
    requests=case when public.push_rate_limits.window_start < now()-interval '1 minute' then 1 else public.push_rate_limits.requests+1 end,
    window_start=case when public.push_rate_limits.window_start < now()-interval '1 minute' then now() else public.push_rate_limits.window_start end
  returning requests into v_count;
  if v_count>60 then raise exception using errcode='54000',message='Push rate limit reached'; end if;
  delete from public.push_events where created_at<now()-interval '7 days';
  -- Bind all alerts, including generic private counts, to this device's actual
  -- admitted credential. A different device on the account cannot keep it joined.
  return query update public.push_devices d set unread_count=least(d.unread_count+1,999999),
    private_pending=d.private_pending or v_private or d.app_lock_enabled or not d.public_previews
  where d.enabled and d.user_id<>p_sender_id and exists (
    select 1 from public.room_members m where m.room_id=p_room_id and m.user_id=d.user_id
      and m.public_key=d.identity_key and m.status='active' and m.verified_at is not null
      and not exists(select 1 from public.room_account_bans a where a.room_id=m.room_id and a.user_id=m.user_id)
      and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)
  ) returning d.id,d.token,d.unread_count,v_private or d.private_pending,d.public_previews,d.app_lock_enabled;
end;
$$;
-- CREATE OR REPLACE retains the existing RPC grants. New moderation/leave RPCs
-- were explicitly restricted above; account bans have no direct write grants.
commit;
