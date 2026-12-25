-- Phase 1: room discovery only. Chat delivery uses client Realtime Broadcast.
-- Run as the project's migration owner, never through an application client.
begin;

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table public.rooms (
  id uuid primary key default gen_random_uuid(),
  creator_id uuid not null default auth.uid() references auth.users(id) on delete cascade,
  creator_public_key text not null,
  is_private boolean not null default false,
  encrypted_metadata text not null,
  auth_verifier_hash text,
  room_salt bytea not null,
  public_metadata_key bytea,
  mls_group_info bytea not null,
  created_at timestamptz not null default now(),

  constraint rooms_creator_key_size check (
    octet_length(decode(creator_public_key, 'base64')) = 32
    and creator_public_key = encode(decode(creator_public_key, 'base64'), 'base64')
  ),
  constraint rooms_salt_size check (octet_length(room_salt) between 16 and 64),
  constraint rooms_metadata_size check (octet_length(encrypted_metadata) between 1 and 131072),
  constraint rooms_group_info_size check (octet_length(mls_group_info) between 1 and 1048576),
  constraint rooms_private_key_shape check (
    (is_private and public_metadata_key is null
      and auth_verifier_hash is not null
      and auth_verifier_hash ~ '^[0-9a-f]{64}$')
    or
    (not is_private and auth_verifier_hash is null
      and public_metadata_key is not null
      and octet_length(public_metadata_key) = 32)
  )
);

create index rooms_created_at_id_idx on public.rooms(created_at desc, id);

comment on table public.rooms is
  'Discovery and encrypted room metadata only. Never insert messages, passwords, identity secrets or MLS private state.';
comment on column public.rooms.auth_verifier_hash is
  'Lowercase hex SHA-256 of a domain-separated Argon2id-derived auth_key; permits offline password guessing.';
comment on column public.rooms.public_metadata_key is
  'Public-room discovery key, intentionally readable by every authenticated user. Never use as an MLS message key.';
comment on column public.rooms.mls_group_info is
  'TLS-serialized public MLS GroupInfo. Not a private group state and not sufficient to join by itself.';

alter table public.rooms enable row level security;

revoke all on public.rooms from public, anon;
grant select, insert, update, delete on public.rooms to authenticated;

create policy rooms_authenticated_read
  on public.rooms for select to authenticated
  using ((select auth.uid()) is not null);

create policy rooms_authenticated_create
  on public.rooms for insert to authenticated
  with check ((select auth.uid()) is not null and creator_id = (select auth.uid()));

create policy rooms_creator_update
  on public.rooms for update to authenticated
  using (creator_id = (select auth.uid()))
  with check (creator_id = (select auth.uid()));

create policy rooms_creator_delete
  on public.rooms for delete to authenticated
  using (creator_id = (select auth.uid()));

-- Keep ownership, room identity and the founder signing key stable. This trigger
-- protects discovery records only; it never sends or stores chat messages.
create function public.enforce_room_identity()
returns trigger
language plpgsql
security invoker
set search_path = ''
as $$
begin
  if new.id is distinct from old.id
      or new.creator_id is distinct from old.creator_id
      or new.creator_public_key is distinct from old.creator_public_key
      or new.created_at is distinct from old.created_at then
    raise exception using errcode = '23514', message = 'Room identity is immutable';
  end if;
  return new;
end;
$$;

revoke all on function public.enforce_room_identity() from public, anon, authenticated;

create trigger rooms_immutable_identity
  before update on public.rooms
  for each row execute function public.enforce_room_identity();

-- This RPC checks a password-derived proof, not the password or metadata key.
-- It intentionally grants no persistent channel membership or database writes.
-- Clients still authenticate every private-room handshake with room_secret_key.
create function public.verify_room_access(p_room_id uuid, p_auth_key text)
returns boolean
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  room_record public.rooms%rowtype;
  auth_bytes bytea;
begin
  if (select auth.uid()) is null then
    return false;
  end if;

  select * into room_record from public.rooms where id = p_room_id;
  if not found then
    return false;
  end if;
  if not room_record.is_private then
    return true;
  end if;
  if p_auth_key is null or octet_length(p_auth_key) > 128 then
    return false;
  end if;

  begin
    auth_bytes := decode(p_auth_key, 'base64');
  exception when invalid_parameter_value or invalid_text_representation then
    return false;
  end;
  if octet_length(auth_bytes) <> 32 then
    return false;
  end if;

  return room_record.auth_verifier_hash = encode(extensions.digest(auth_bytes, 'sha256'), 'hex');
end;
$$;

revoke all on function public.verify_room_access(uuid, text) from public, anon;
grant execute on function public.verify_room_access(uuid, text) to authenticated;

-- Realtime owns its schema and already enables RLS. Only policies are installed
-- here: current hosted projects forbid ALTERing realtime-owned objects.
-- Both public and password-protected application rooms use private:true channels.
-- A Supabase anonymous SIGNED-IN user has role authenticated, not role anon.
create policy rooms_realtime_receive
  on realtime.messages for select to authenticated
  using (
    (select auth.uid()) is not null
    and extension in ('broadcast', 'presence')
    and topic = (select realtime.topic())
    and exists (
      select 1 from public.rooms r
      where 'room:' || r.id::text = (select realtime.topic())
    )
  );

create policy rooms_realtime_send
  on realtime.messages for insert to authenticated
  with check (
    (select auth.uid()) is not null
    and extension in ('broadcast', 'presence')
    and topic = (select realtime.topic())
    and exists (
      select 1 from public.rooms r
      where 'room:' || r.id::text = (select realtime.topic())
    )
  );

-- Do not add rooms to supabase_realtime or create a chat publication/trigger.
-- WebSocket Broadcast and Presence do not depend on Postgres Changes.
commit;
