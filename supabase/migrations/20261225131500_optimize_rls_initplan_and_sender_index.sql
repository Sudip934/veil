CREATE INDEX IF NOT EXISTS idx_dm_envelopes_sender_id
  ON public.dm_envelopes (sender_id);

DROP POLICY IF EXISTS contacts_owner_read ON public.contacts;
CREATE POLICY contacts_owner_read ON public.contacts FOR SELECT TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND owner_id = (SELECT auth.uid())
  );

DROP POLICY IF EXISTS contacts_owner_insert ON public.contacts;
CREATE POLICY contacts_owner_insert ON public.contacts FOR INSERT TO authenticated
  WITH CHECK (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND owner_id = (SELECT auth.uid())
    AND contact_user_id <> (SELECT auth.uid())
  );

DROP POLICY IF EXISTS contacts_owner_delete ON public.contacts;
CREATE POLICY contacts_owner_delete ON public.contacts FOR DELETE TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND owner_id = (SELECT auth.uid())
  );

DROP POLICY IF EXISTS dm_conversations_participant_read ON public.dm_conversations;
CREATE POLICY dm_conversations_participant_read ON public.dm_conversations FOR SELECT TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND ((SELECT auth.uid()) = user_a OR (SELECT auth.uid()) = user_b)
  );

DROP POLICY IF EXISTS dm_envelopes_recipient_read ON public.dm_envelopes;
CREATE POLICY dm_envelopes_recipient_read ON public.dm_envelopes FOR SELECT TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND recipient_id = (SELECT auth.uid())
  );

DROP POLICY IF EXISTS dm_envelopes_recipient_delete ON public.dm_envelopes;
CREATE POLICY dm_envelopes_recipient_delete ON public.dm_envelopes FOR DELETE TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND recipient_id = (SELECT auth.uid())
  );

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
  );

DROP POLICY IF EXISTS user_key_packages_no_direct_access ON public.user_key_packages;
CREATE POLICY user_key_packages_no_direct_access ON public.user_key_packages FOR ALL TO authenticated
  USING (false)
  WITH CHECK (false);

DROP POLICY IF EXISTS user_profiles_scoped_read ON public.user_profiles;
CREATE POLICY user_profiles_scoped_read ON public.user_profiles FOR SELECT TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND (
      user_id = (SELECT auth.uid())
      OR EXISTS (
        SELECT 1 FROM public.contacts c
        WHERE c.owner_id = (SELECT auth.uid()) AND c.contact_user_id = user_profiles.user_id
      )
      OR EXISTS (
        SELECT 1 FROM public.dm_conversations d
        WHERE (d.user_a = (SELECT auth.uid()) AND d.user_b = user_profiles.user_id)
           OR (d.user_b = (SELECT auth.uid()) AND d.user_a = user_profiles.user_id)
      )
    )
  );

DROP POLICY IF EXISTS dm_realtime_receive ON realtime.messages;
CREATE POLICY dm_realtime_receive ON realtime.messages FOR SELECT TO authenticated
  USING (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND extension = ANY (ARRAY['broadcast'::text, 'presence'::text])
    AND topic = (SELECT realtime.topic())
    AND public.can_use_dm_channel((SELECT realtime.topic()))
  );

DROP POLICY IF EXISTS dm_realtime_send ON realtime.messages;
CREATE POLICY dm_realtime_send ON realtime.messages FOR INSERT TO authenticated
  WITH CHECK (
    COALESCE(((SELECT auth.jwt()) ->> 'is_anonymous')::boolean, false) = false
    AND extension = ANY (ARRAY['broadcast'::text, 'presence'::text])
    AND topic = (SELECT realtime.topic())
    AND public.can_use_dm_channel((SELECT realtime.topic()))
  );
