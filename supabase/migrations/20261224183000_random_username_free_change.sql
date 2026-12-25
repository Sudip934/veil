alter table public.user_profiles
  add column if not exists free_username_change_available boolean not null default false;

drop function if exists public.claim_or_update_username(text, text);

create or replace function public.claim_or_update_username(
  p_username text,
  p_public_key text,
  p_is_random boolean default false
)
returns table(
  user_id uuid,
  username text,
  public_key text,
  username_updated_at timestamptz,
  free_username_change_available boolean
)
language plpgsql
security definer
set search_path to ''
as $function$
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
      insert into public.user_profiles(
        user_id, username, public_key, username_updated_at, free_username_change_available
      )
      values (v_uid, v_clean, p_public_key, now(), coalesce(p_is_random, false))
      returning * into v_existing;
    exception when unique_violation then
      raise exception using errcode = '23505', message = 'That username is already picked';
    end;
  else
    if v_existing.username <> v_clean then
      if not v_existing.free_username_change_available then
        v_next_allowed := v_existing.username_updated_at + interval '30 days';
        if v_next_allowed > now() then
          raise exception using errcode = '42501',
            message = 'You can change your username again on ' || to_char(v_next_allowed at time zone 'UTC', 'Mon DD, YYYY');
        end if;
      end if;
      begin
        update public.user_profiles p
        set username = v_clean,
            public_key = p_public_key,
            username_updated_at = now(),
            free_username_change_available = false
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

  return query
    select
      v_existing.user_id,
      v_existing.username,
      v_existing.public_key,
      v_existing.username_updated_at,
      v_existing.free_username_change_available;
end;
$function$;

revoke all on function public.claim_or_update_username(text, text, boolean) from public, anon;
grant execute on function public.claim_or_update_username(text, text, boolean) to authenticated;
