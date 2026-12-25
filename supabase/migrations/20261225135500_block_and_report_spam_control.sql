CREATE TABLE IF NOT EXISTS public.blocked_users (
  blocker_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  blocked_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  created_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (blocker_id, blocked_id),
  CHECK (blocker_id <> blocked_id)
);

CREATE INDEX IF NOT EXISTS idx_blocked_users_blocked_id
  ON public.blocked_users (blocked_id);

ALTER TABLE public.blocked_users ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.blocked_users FROM PUBLIC, anon;
GRANT SELECT, INSERT, DELETE ON public.blocked_users TO authenticated;

CREATE POLICY "blocked_users_owner_select"
  ON public.blocked_users FOR SELECT TO authenticated
  USING ((SELECT auth.uid()) = blocker_id);

CREATE POLICY "blocked_users_owner_insert"
  ON public.blocked_users FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.uid()) = blocker_id AND blocker_id <> blocked_id);

CREATE POLICY "blocked_users_owner_delete"
  ON public.blocked_users FOR DELETE TO authenticated
  USING ((SELECT auth.uid()) = blocker_id);

CREATE TABLE IF NOT EXISTS public.abuse_reports (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  reporter_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reported_user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  reason text NOT NULL CHECK (char_length(reason) BETWEEN 2 AND 64),
  details text NOT NULL DEFAULT '' CHECK (char_length(details) <= 500),
  created_at timestamptz NOT NULL DEFAULT now(),
  CHECK (reporter_id <> reported_user_id)
);

CREATE INDEX IF NOT EXISTS idx_abuse_reports_reported_user_id
  ON public.abuse_reports (reported_user_id);

ALTER TABLE public.abuse_reports ENABLE ROW LEVEL SECURITY;

REVOKE ALL ON public.abuse_reports FROM PUBLIC, anon;
GRANT INSERT ON public.abuse_reports TO authenticated;

CREATE POLICY "abuse_reports_owner_insert"
  ON public.abuse_reports FOR INSERT TO authenticated
  WITH CHECK ((SELECT auth.uid()) = reporter_id AND reporter_id <> reported_user_id);

DROP POLICY IF EXISTS dm_envelopes_sender_insert ON public.dm_envelopes;
CREATE POLICY dm_envelopes_sender_insert ON public.dm_envelopes FOR INSERT TO authenticated
  WITH CHECK (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND sender_id = (SELECT auth.uid())
    AND EXISTS (
      SELECT 1 FROM public.dm_conversations d
      WHERE d.id = dm_envelopes.conversation_id
        AND ((d.user_a = dm_envelopes.sender_id AND d.user_b = dm_envelopes.recipient_id)
          OR (d.user_b = dm_envelopes.sender_id AND d.user_a = dm_envelopes.recipient_id))
    )
    AND NOT EXISTS (
      SELECT 1 FROM public.blocked_users b
      WHERE (b.blocker_id = dm_envelopes.recipient_id AND b.blocked_id = dm_envelopes.sender_id)
         OR (b.blocker_id = dm_envelopes.sender_id AND b.blocked_id = dm_envelopes.recipient_id)
    )
  );
