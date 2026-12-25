-- 1. Fast prefix/substring username search for live auto-search
CREATE INDEX IF NOT EXISTS user_profiles_username_pattern_idx
  ON public.user_profiles (username text_pattern_ops);

CREATE OR REPLACE FUNCTION public.search_users(
  p_query text,
  p_limit int DEFAULT 15
)
RETURNS TABLE (
  user_id uuid,
  username text,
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

  v_clean := lower(btrim(COALESCE(p_query, '')));
  IF length(v_clean) < 1 OR length(v_clean) > 24 THEN
    RETURN;
  END IF;

  v_escaped := replace(replace(replace(v_clean, '\', '\\'), '%', '\%'), '_', '\_');

  RETURN QUERY
  SELECT p.user_id, p.username, p.public_key
  FROM public.user_profiles p
  WHERE p.user_id <> v_me
    AND (
      p.username LIKE v_escaped || '%' ESCAPE '\'
      OR p.username LIKE '%' || v_escaped || '%' ESCAPE '\'
    )
  ORDER BY
    CASE WHEN p.username LIKE v_escaped || '%' ESCAPE '\' THEN 0 ELSE 1 END,
    p.username ASC
  LIMIT v_limit;
END;
$$;

REVOKE ALL ON FUNCTION public.search_users(text, int) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.search_users(text, int) TO authenticated;

-- 2. Privacy-preserving delivery & read receipt watermarks (timestamps only)
ALTER TABLE public.dm_conversations
  ADD COLUMN IF NOT EXISTS user_a_delivered_at timestamptz,
  ADD COLUMN IF NOT EXISTS user_b_delivered_at timestamptz,
  ADD COLUMN IF NOT EXISTS user_a_read_at timestamptz,
  ADD COLUMN IF NOT EXISTS user_b_read_at timestamptz;

CREATE OR REPLACE FUNCTION public.mark_dm_receipt(
  p_conversation_id uuid,
  p_status text
)
RETURNS TABLE (
  peer_delivered_at timestamptz,
  peer_read_at timestamptz
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_me uuid := auth.uid();
  v_now timestamptz := now();
  v_row public.dm_conversations%ROWTYPE;
BEGIN
  IF v_me IS NULL THEN
    RAISE EXCEPTION 'Not authenticated';
  END IF;
  IF p_status NOT IN ('delivered', 'read') THEN
    RAISE EXCEPTION 'Invalid receipt status';
  END IF;

  SELECT * INTO v_row
  FROM public.dm_conversations
  WHERE id = p_conversation_id
    AND (user_a = v_me OR user_b = v_me)
  FOR UPDATE;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Conversation not found';
  END IF;

  IF v_row.user_a = v_me THEN
    UPDATE public.dm_conversations
    SET
      user_a_delivered_at = GREATEST(COALESCE(user_a_delivered_at, v_now), v_now),
      user_a_read_at = CASE
        WHEN p_status = 'read' THEN GREATEST(COALESCE(user_a_read_at, v_now), v_now)
        ELSE user_a_read_at
      END
    WHERE id = p_conversation_id;

    RETURN QUERY SELECT v_row.user_b_delivered_at, v_row.user_b_read_at;
  ELSE
    UPDATE public.dm_conversations
    SET
      user_b_delivered_at = GREATEST(COALESCE(user_b_delivered_at, v_now), v_now),
      user_b_read_at = CASE
        WHEN p_status = 'read' THEN GREATEST(COALESCE(user_b_read_at, v_now), v_now)
        ELSE user_b_read_at
      END
    WHERE id = p_conversation_id;

    RETURN QUERY SELECT v_row.user_a_delivered_at, v_row.user_a_read_at;
  END IF;
END;
$$;

REVOKE ALL ON FUNCTION public.mark_dm_receipt(uuid, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.mark_dm_receipt(uuid, text) TO authenticated;
