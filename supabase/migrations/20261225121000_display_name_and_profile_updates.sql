-- 1. Add unlimited-change display_name to user_profiles
ALTER TABLE public.user_profiles
  ADD COLUMN IF NOT EXISTS display_name text NOT NULL DEFAULT '';

-- 2. Unlimited display name update RPC (never touches 30-day username cooldown)
CREATE OR REPLACE FUNCTION public.update_display_name(
  p_display_name text
)
RETURNS TABLE (
  user_id uuid,
  username text,
  display_name text,
  public_key text,
  username_updated_at timestamptz,
  free_username_change_available boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me uuid := auth.uid();
  v_clean text;
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  v_clean := btrim(COALESCE(p_display_name, ''));
  IF length(v_clean) > 40 THEN
    RAISE EXCEPTION 'Name must be 40 characters or fewer.';
  END IF;

  RETURN QUERY
  UPDATE public.user_profiles p
  SET display_name = v_clean
  WHERE p.user_id = v_me
  RETURNING
    p.user_id,
    p.username,
    p.display_name,
    p.public_key,
    p.username_updated_at,
    p.free_username_change_available;
END;
$$;

REVOKE ALL ON FUNCTION public.update_display_name(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.update_display_name(text) TO authenticated;

-- 3. Update claim_or_update_username to accept optional display_name and return it
DROP FUNCTION IF EXISTS public.claim_or_update_username(text, text, boolean);
CREATE OR REPLACE FUNCTION public.claim_or_update_username(
  p_username text,
  p_public_key text,
  p_is_random boolean DEFAULT false,
  p_display_name text DEFAULT NULL
)
RETURNS TABLE (
  user_id uuid,
  username text,
  display_name text,
  public_key text,
  username_updated_at timestamptz,
  free_username_change_available boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me uuid := auth.uid();
  v_clean text := lower(btrim(COALESCE(p_username, '')));
  v_name text := CASE WHEN p_display_name IS NULL THEN NULL ELSE btrim(p_display_name) END;
  v_existing public.user_profiles%ROWTYPE;
  v_now timestamptz := now();
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF v_clean !~ '^[a-z][a-z0-9_]{2,23}$' THEN
    RAISE EXCEPTION 'Use 3 to 24 lowercase letters, numbers, or underscores starting with a letter.';
  END IF;
  IF v_name IS NOT NULL AND length(v_name) > 40 THEN
    RAISE EXCEPTION 'Name must be 40 characters or fewer.';
  END IF;

  SELECT * INTO v_existing FROM public.user_profiles WHERE public.user_profiles.user_id = v_me FOR UPDATE;

  IF NOT FOUND THEN
    RETURN QUERY
    INSERT INTO public.user_profiles (
      user_id, username, display_name, public_key, username_updated_at, free_username_change_available
    )
    VALUES (
      v_me, v_clean, COALESCE(v_name, ''), p_public_key, v_now, COALESCE(p_is_random, false)
    )
    RETURNING
      public.user_profiles.user_id,
      public.user_profiles.username,
      public.user_profiles.display_name,
      public.user_profiles.public_key,
      public.user_profiles.username_updated_at,
      public.user_profiles.free_username_change_available;
    RETURN;
  END IF;

  IF v_existing.username = v_clean THEN
    RETURN QUERY
    UPDATE public.user_profiles p
    SET
      public_key = p_public_key,
      display_name = COALESCE(v_name, p.display_name)
    WHERE p.user_id = v_me
    RETURNING
      p.user_id,
      p.username,
      p.display_name,
      p.public_key,
      p.username_updated_at,
      p.free_username_change_available;
    RETURN;
  END IF;

  IF NOT v_existing.free_username_change_available
     AND v_existing.username_updated_at + interval '30 days' > v_now THEN
    RAISE EXCEPTION 'You can change your username once every 30 days.';
  END IF;

  RETURN QUERY
  UPDATE public.user_profiles p
  SET
    username = v_clean,
    display_name = COALESCE(v_name, p.display_name),
    public_key = p_public_key,
    username_updated_at = v_now,
    free_username_change_available = false
  WHERE p.user_id = v_me
  RETURNING
    p.user_id,
    p.username,
    p.display_name,
    p.public_key,
    p.username_updated_at,
    p.free_username_change_available;
END;
$$;

REVOKE ALL ON FUNCTION public.claim_or_update_username(text, text, boolean, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.claim_or_update_username(text, text, boolean, text) TO authenticated;

-- 4. Update search_users and find_user to include display_name
DROP FUNCTION IF EXISTS public.search_users(text, int);
CREATE OR REPLACE FUNCTION public.search_users(
  p_query text,
  p_limit int DEFAULT 15
)
RETURNS TABLE (
  user_id uuid,
  username text,
  display_name text,
  public_key text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me uuid := auth.uid();
  v_clean text;
  v_escaped text;
  v_limit int := LEAST(GREATEST(COALESCE(p_limit, 15), 1), 20);
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;

  v_clean := lower(btrim(regexp_replace(COALESCE(p_query, ''), '^@+', '')));
  IF length(v_clean) < 1 OR length(v_clean) > 40 THEN
    RETURN;
  END IF;

  v_escaped := replace(replace(replace(v_clean, '\', '\\'), '%', '\%'), '_', '\_');

  RETURN QUERY
  SELECT p.user_id, p.username, p.display_name, p.public_key
  FROM public.user_profiles p
  WHERE p.user_id <> v_me
    AND (
      p.username LIKE v_escaped || '%' ESCAPE '\'
      OR p.username LIKE '%' || v_escaped || '%' ESCAPE '\'
      OR lower(p.display_name) LIKE v_escaped || '%' ESCAPE '\'
      OR lower(p.display_name) LIKE '%' || v_escaped || '%' ESCAPE '\'
    )
  ORDER BY
    CASE WHEN p.username LIKE v_escaped || '%' ESCAPE '\' THEN 0
         WHEN lower(p.display_name) LIKE v_escaped || '%' ESCAPE '\' THEN 1
         ELSE 2 END,
    p.username ASC
  LIMIT v_limit;
END;
$$;

REVOKE ALL ON FUNCTION public.search_users(text, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_users(text, int) TO authenticated;

DROP FUNCTION IF EXISTS public.find_user(text);
CREATE OR REPLACE FUNCTION public.find_user(
  p_query text
)
RETURNS TABLE (
  user_id uuid,
  username text,
  display_name text,
  public_key text
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me uuid := auth.uid();
  v_clean text := lower(btrim(regexp_replace(COALESCE(p_query, ''), '^@+', '')));
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  RETURN QUERY
  SELECT p.user_id, p.username, p.display_name, p.public_key
  FROM public.user_profiles p
  WHERE p.username = v_clean AND p.user_id <> v_me
  LIMIT 1;
END;
$$;

REVOKE ALL ON FUNCTION public.find_user(text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.find_user(text) TO authenticated;
