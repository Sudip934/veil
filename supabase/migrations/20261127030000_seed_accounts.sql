-- Phrase credentials are a separate, irreversible account method. No phrase,
-- entropy, display name, MLS private key or chat state is stored by this migration.
begin;

create function public.protect_seed_account_credentials() returns trigger
language plpgsql security definer set search_path='' as $$
declare has_passkey boolean;
begin
  -- GoTrue owns auth.users. Even a valid logged-in phrase session cannot replace
  -- its login credential with a recoverable email/password or phone credential.
  -- A database administrator could remove this trigger; this is not protection
  -- from the operator of the authentication infrastructure itself.
  if old.raw_app_meta_data->>'veil_auth_method'='phrase' and (
      new.email is distinct from old.email
      or new.encrypted_password is distinct from old.encrypted_password
      or new.phone is distinct from old.phone
      or new.is_anonymous is distinct from old.is_anonymous
      or coalesce(new.raw_app_meta_data->>'veil_auth_method','') <> 'phrase'
  ) then
    raise exception using errcode='42501',
      message='Phrase account credentials cannot be reset or changed';
  end if;
  if new.raw_app_meta_data->>'veil_auth_method'='phrase'
      and coalesce(old.raw_app_meta_data->>'veil_auth_method','')<>'phrase' then
    if new.is_anonymous is distinct from false or new.email is null
        or new.email !~ '^v1\.[a-z2-7]{51}[aq]@seed\.veil\.invalid$'
        or nullif(new.encrypted_password,'') is null or nullif(new.phone,'') is not null
        or exists (select 1 from auth.identities i where i.user_id=new.id
          and (i.provider<>'email' or lower(coalesce(i.identity_data->>'email',''))<>lower(new.email))) then
      raise exception using errcode='42501',message='Phrase accounts require an exclusive phrase login';
    end if;
    if pg_catalog.to_regclass('auth.webauthn_credentials') is not null then
      execute 'select exists(select 1 from auth.webauthn_credentials where user_id=$1)'
        into has_passkey using new.id;
      if has_passkey then
        raise exception using errcode='42501',message='Phrase accounts require an exclusive phrase login';
      end if;
    end if;
  end if;
  return new;
end;
$$;
revoke all on function public.protect_seed_account_credentials() from public,anon,authenticated;
create trigger veil_seed_credentials_immutable before update on auth.users
for each row execute function public.protect_seed_account_credentials();

create function public.protect_seed_account_identities() returns trigger
language plpgsql security definer set search_path='' as $$
declare bound_email text; bound_method text;
begin
  if tg_op='UPDATE' then
    if old.user_id is distinct from new.user_id and exists (
      select 1 from auth.users u where u.id=old.user_id
      and u.raw_app_meta_data->>'veil_auth_method'='phrase'
    ) then
      raise exception using errcode='42501',message='Phrase account identity cannot be moved';
    end if;
  end if;
  -- Lock even an anonymous user: a concurrent link must serialize against the
  -- UPDATE that seals the user, rather than reading an old anonymous snapshot.
  select u.email,u.raw_app_meta_data->>'veil_auth_method' into bound_email,bound_method
    from auth.users u where u.id=new.user_id for update;
  if bound_method='phrase' and (
      bound_email is null or new.provider<>'email' or
      lower(coalesce(new.identity_data->>'email',''))<>lower(bound_email)
  ) then
    raise exception using errcode='42501',
      message='Phrase accounts cannot link another login method';
  end if;
  return new;
end;
$$;
revoke all on function public.protect_seed_account_identities() from public,anon,authenticated;
create trigger veil_seed_identities_immutable before insert or update on auth.identities
for each row execute function public.protect_seed_account_identities();

create function public.protect_seed_account_passkeys() returns trigger
language plpgsql security definer set search_path='' as $$
declare bound_method text;
begin
  select u.raw_app_meta_data->>'veil_auth_method' into bound_method
    from auth.users u where u.id=new.user_id for update;
  if bound_method='phrase' then
    raise exception using errcode='42501',message='Phrase accounts cannot add a passkey login';
  end if;
  return new;
end;
$$;
revoke all on function public.protect_seed_account_passkeys() from public,anon,authenticated;
-- Older Auth versions have no passkey table. Keep project Passkeys disabled
-- until this guard is installed if a future Auth upgrade creates the table.
do $$ begin
  if pg_catalog.to_regclass('auth.webauthn_credentials') is not null then
    execute 'create trigger veil_seed_passkeys_immutable before insert or update on auth.webauthn_credentials for each row execute function public.protect_seed_account_passkeys()';
  end if;
end $$;

-- The Edge Function fails closed without this migration's immutable-credential
-- guard. Service-only: clients cannot use this function to enroll an account.
create function public.seed_account_protocol_version() returns integer
language sql stable set search_path='' as $$
  select case when pg_catalog.to_regclass('auth.webauthn_credentials') is null or exists (
    select 1 from pg_catalog.pg_trigger where tgrelid=pg_catalog.to_regclass('auth.webauthn_credentials')
      and tgname='veil_seed_passkeys_immutable' and tgenabled<>'D'
  ) then 1 else 0 end;
$$;
revoke all on function public.seed_account_protocol_version() from public,anon,authenticated;
grant execute on function public.seed_account_protocol_version() to service_role;

commit;
