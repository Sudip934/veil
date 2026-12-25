-- Optional FCM delivery. Apply after the server membership migration.
-- Stores routing metadata and counters only, never message bodies or names.
begin;
create table public.push_devices (
  id uuid primary key,
  user_id uuid not null references auth.users(id) on delete cascade,
  token text not null unique check (length(token) between 20 and 4096),
  platform text not null check (platform in ('android','ios')),
  enabled boolean not null default false,
  public_previews boolean not null default false,
  app_lock_enabled boolean not null default true,
  preview_public_key text,
  identity_key text,
  key_signature text,
  unread_count integer not null default 0 check (unread_count >= 0),
  private_pending boolean not null default false,
  updated_at timestamptz not null default now()
);
create index push_devices_user on public.push_devices(user_id) where enabled;
create table public.push_events (
  room_id uuid not null references public.rooms(id) on delete cascade,
  message_id uuid not null,
  sender_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(room_id,message_id)
);
create index push_events_created on public.push_events(created_at);
create table public.push_rate_limits (
  user_id uuid primary key references auth.users(id) on delete cascade,
  window_start timestamptz not null default now(),
  requests integer not null default 0
);
alter table public.push_devices enable row level security;
alter table public.push_events enable row level security;
alter table public.push_rate_limits enable row level security;
revoke all on public.push_devices,public.push_events,public.push_rate_limits from public,anon,authenticated;
grant select on public.push_devices to authenticated;
grant all on public.push_devices,public.push_events,public.push_rate_limits to service_role;
create policy push_own_devices on public.push_devices for select to authenticated
using (user_id=(select auth.uid()));

create function public.register_push_device(p_device_id uuid,p_token text,p_platform text,
  p_enabled boolean,p_public_previews boolean,p_app_lock_enabled boolean,
  p_preview_public_key text default null,p_identity_key text default null,p_key_signature text default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_uid uuid := (select auth.uid());
begin
  if v_uid is null then raise exception using errcode='42501',message='Sign in first'; end if;
  if length(p_token) not between 20 and 4096 or p_token ~ '\s' or p_platform not in ('android','ios') then
    raise exception using errcode='22023',message='Invalid push registration';
  end if;
  if exists(select 1 from public.push_devices where (id=p_device_id or token=p_token) and user_id<>v_uid) then
    raise exception using errcode='42501',message='Device registration belongs to another account';
  end if;
  if p_preview_public_key is not null or p_identity_key is not null or p_key_signature is not null then
    if p_preview_public_key is null or p_identity_key is null or p_key_signature is null
      or octet_length(decode(p_preview_public_key,'base64'))<>32
      or octet_length(decode(p_identity_key,'base64'))<>32
      or octet_length(decode(p_key_signature,'base64'))<>64 then
      raise exception using errcode='22023',message='Invalid notification key bundle';
    end if;
  end if;
  -- Serialize per-account registration limits, including concurrent requests.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(v_uid::text,0));
  if not exists(select 1 from public.push_devices where id=p_device_id) and
    (select count(*) from public.push_devices where user_id=v_uid)>=5 then
    raise exception using errcode='54000',message='Device registration limit reached';
  end if;
  insert into public.push_devices(id,user_id,token,platform,enabled,public_previews,app_lock_enabled,
    preview_public_key,identity_key,key_signature)
  values(p_device_id,v_uid,p_token,p_platform,p_enabled,p_public_previews,p_app_lock_enabled,
    p_preview_public_key,p_identity_key,p_key_signature)
  on conflict(id) do update set token=excluded.token,platform=excluded.platform,
    enabled=excluded.enabled,public_previews=excluded.public_previews,
    app_lock_enabled=excluded.app_lock_enabled,preview_public_key=excluded.preview_public_key,
    identity_key=excluded.identity_key,key_signature=excluded.key_signature,updated_at=now()
    where public.push_devices.user_id=v_uid;
  if not found then raise exception using errcode='42501',message='Device registration belongs to another account'; end if;
end;
$$;
-- Only active members of a public server may fetch notification public keys.
-- Senders must independently verify each bundle's identity signature and check
-- that credential against the actual MLS recipient snapshot for this message.
create function public.get_push_recipient_keys(p_room_id uuid)
returns table(device_id uuid,user_id uuid,identity_key text,preview_public_key text,key_signature text)
language plpgsql security definer set search_path='' as $$
declare v_uid uuid := (select auth.uid());
begin
  if not exists(select 1 from public.room_members m where m.room_id=p_room_id
    and m.user_id=v_uid and m.status='active' and m.verified_at is not null
    and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)) then
    raise exception using errcode='42501',message='Active verified membership required';
  end if;
  return query select d.id,d.user_id,d.identity_key,d.preview_public_key,d.key_signature
    from public.push_devices d join public.room_members m on m.user_id=d.user_id
    join public.rooms r on r.id=m.room_id
    where m.room_id=p_room_id and not r.is_private and m.status='active' and m.verified_at is not null
      and d.enabled and d.public_previews and not d.app_lock_enabled and d.user_id<>v_uid
      and d.identity_key=m.public_key and d.preview_public_key is not null and d.key_signature is not null
      and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)
    limit 500;
end;
$$;
create function public.remove_push_device(p_device_id uuid) returns void
language sql security definer set search_path='' as $$
  delete from public.push_devices where id=p_device_id and user_id=(select auth.uid());
$$;
create function public.reset_push_count() returns void
language sql security definer set search_path='' as $$
  update public.push_devices set unread_count=0,private_pending=false where user_id=(select auth.uid());
$$;

-- Only the Edge Function service client may access other devices' tokens.
-- Caller identity must come from auth.getUser(jwt), never from request JSON.
create function public.claim_message_push(p_sender_id uuid,p_room_id uuid,p_message_id uuid)
returns table(device_id uuid,device_token text,new_count integer,private_room boolean,
  allow_preview boolean,lock_enabled boolean)
language plpgsql security definer set search_path='' as $$
declare v_private boolean; v_count integer; v_inserted integer;
begin
  select r.is_private into v_private from public.rooms r
  join public.room_members m on m.room_id=r.id and m.user_id=p_sender_id
  where r.id=p_room_id and m.status='active' and m.verified_at is not null
    and not exists(select 1 from public.room_bans b where b.room_id=r.id and b.public_key=m.public_key);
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
  -- Opportunistic bounded-age cleanup. No message contents are retained.
  delete from public.push_events where created_at<now()-interval '7 days';
  return query update public.push_devices d set unread_count=least(d.unread_count+1,999999),
    private_pending=d.private_pending or v_private or d.app_lock_enabled or not d.public_previews
  where d.enabled and d.user_id<>p_sender_id and exists (
    select 1 from public.room_members m where m.room_id=p_room_id and m.user_id=d.user_id
      and m.status='active' and m.verified_at is not null
      and not exists(select 1 from public.room_bans b where b.room_id=m.room_id and b.public_key=m.public_key)
  ) returning d.id,d.token,d.unread_count,v_private or d.private_pending,d.public_previews,d.app_lock_enabled;
end;
$$;
revoke all on function public.register_push_device(uuid,text,text,boolean,boolean,boolean,text,text,text),
  public.remove_push_device(uuid),public.reset_push_count(),public.get_push_recipient_keys(uuid) from public,anon;
grant execute on function public.register_push_device(uuid,text,text,boolean,boolean,boolean,text,text,text),
  public.remove_push_device(uuid),public.reset_push_count(),public.get_push_recipient_keys(uuid) to authenticated;
revoke all on function public.claim_message_push(uuid,uuid,uuid) from public,anon,authenticated;
grant execute on function public.claim_message_push(uuid,uuid,uuid) to service_role;
commit;
