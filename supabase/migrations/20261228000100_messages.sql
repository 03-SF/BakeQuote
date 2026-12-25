BEGIN;
-- Phase 4: conversation list, live messages and private photos.
--
-- After a block, both people keep the messages they already have, but nobody
-- can send. communication_participant() still means "may send".

DROP POLICY conversations_participant ON public.order_conversations;
DROP POLICY messages_participant ON public.order_messages;
CREATE POLICY conversations_participant ON public.order_conversations
FOR SELECT TO authenticated USING(public.request_participant(order_id));
CREATE POLICY messages_participant ON public.order_messages
FOR SELECT TO authenticated USING(public.request_participant(order_id));

-- A photo can be sent without text.
ALTER TABLE public.order_messages DROP CONSTRAINT order_messages_body_check;
ALTER TABLE public.order_messages ADD CONSTRAINT order_messages_body_check
 CHECK(char_length(body)<=4000 AND (char_length(btrim(body))>0 OR cardinality(attachment_paths)>0));

-- Photos are registered before they are uploaded, then belong to one message.
CREATE TABLE public.message_uploads(
 path text PRIMARY KEY,
 order_id uuid NOT NULL REFERENCES public.order_requests(id) ON DELETE CASCADE,
 uploader_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 message_id uuid REFERENCES public.order_messages(id) ON DELETE CASCADE,
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX message_uploads_owner ON public.message_uploads(uploader_id,order_id) WHERE message_id IS NULL;
ALTER TABLE public.message_uploads ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.message_uploads FROM PUBLIC,anon,authenticated;
GRANT SELECT ON public.message_uploads TO authenticated;
CREATE POLICY message_uploads_self ON public.message_uploads
FOR SELECT TO authenticated USING(uploader_id=(SELECT auth.uid()));

-- Whether the caller may add to this conversation now.
CREATE FUNCTION public.conversation_open(p_order_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT public.communication_participant(p_order_id) AND EXISTS(
  SELECT 1 FROM public.order_requests WHERE id=p_order_id AND status NOT IN ('declined','withdrawn','cancelled'))
$$;

-- The server names the file, so a path always belongs to the right order.
CREATE FUNCTION public.new_message_upload(p_order_id uuid,p_extension text) RETURNS text
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE made text;
BEGIN
 PERFORM 1 FROM public.order_requests WHERE id=p_order_id AND public.request_participant(id) FOR UPDATE;
 IF NOT FOUND OR NOT public.communication_participant(p_order_id)
  THEN RAISE EXCEPTION 'Conversation unavailable' USING ERRCODE='42501'; END IF;
 IF NOT public.conversation_open(p_order_id)
  THEN RAISE EXCEPTION 'Messaging window is closed' USING ERRCODE='23514'; END IF;
 IF p_extension IS NULL OR p_extension NOT IN ('jpg','png','webp')
  THEN RAISE EXCEPTION 'Choose a JPEG, PNG or WebP image.' USING ERRCODE='22023'; END IF;
 IF (SELECT count(*) FROM public.message_uploads
  WHERE order_id=p_order_id AND uploader_id=auth.uid() AND message_id IS NULL)>=10
  THEN RAISE EXCEPTION 'Too many unsent photos.' USING ERRCODE='22023'; END IF;
 made:=p_order_id::text||'/'||gen_random_uuid()::text||'.'||p_extension;
 INSERT INTO public.message_uploads(path,order_id,uploader_id) VALUES(made,p_order_id,auth.uid());
 RETURN made;
END $$;

-- Forgets an unsent photo; the app deletes the file first.
CREATE FUNCTION public.discard_message_upload(p_path text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 DELETE FROM public.message_uploads WHERE path=p_path AND uploader_id=auth.uid() AND message_id IS NULL;
END $$;

CREATE FUNCTION public.message_object_access(p_path text,p_action text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM public.message_uploads u WHERE u.path=p_path AND CASE p_action
  WHEN 'read' THEN u.uploader_id=auth.uid() OR (u.message_id IS NOT NULL AND public.request_participant(u.order_id))
  WHEN 'insert' THEN u.uploader_id=auth.uid() AND u.message_id IS NULL AND public.conversation_open(u.order_id)
  WHEN 'delete' THEN u.uploader_id=auth.uid() AND u.message_id IS NULL
  ELSE false END)
$$;
DROP POLICY private_membership_closed ON storage.objects;
DROP POLICY conversation_media_participant_read ON storage.objects;
DROP POLICY conversation_media_participant_insert ON storage.objects;
CREATE POLICY message_images_read ON storage.objects FOR SELECT TO authenticated
 USING(bucket_id='conversation-attachments' AND public.message_object_access(name,'read'));
CREATE POLICY message_images_insert ON storage.objects FOR INSERT TO authenticated
 WITH CHECK(bucket_id='conversation-attachments' AND public.message_object_access(name,'insert'));
CREATE POLICY message_images_delete ON storage.objects FOR DELETE TO authenticated
 USING(bucket_id='conversation-attachments' AND public.message_object_access(name,'delete'));

CREATE OR REPLACE FUNCTION public.send_order_message(
 p_order_id uuid,p_client_message_id uuid,p_body text,p_attachment_paths text[] DEFAULT '{}'
) RETURNS public.order_messages
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; m public.order_messages; recipient uuid;
 paths text[]:=coalesce(p_attachment_paths,'{}'); content text:=btrim(coalesce(p_body,''));
BEGIN
 SELECT * INTO r FROM public.order_requests WHERE id=p_order_id AND public.request_participant(id) FOR UPDATE;
 IF r.id IS NULL THEN RAISE EXCEPTION 'Conversation unavailable' USING ERRCODE='42501'; END IF;
 IF p_client_message_id IS NULL THEN RAISE EXCEPTION 'Invalid message' USING ERRCODE='22023'; END IF;
 -- A retry after a lost reply returns the message that was already sent.
 SELECT * INTO m FROM public.order_messages WHERE order_id=r.id AND client_message_id=p_client_message_id;
 IF FOUND THEN
  IF m.sender_id<>auth.uid() OR m.body<>content OR m.attachment_paths<>paths
   THEN RAISE EXCEPTION 'Message retry does not match the original' USING ERRCODE='23505'; END IF;
  RETURN m;
 END IF;
 IF NOT public.communication_participant(r.id) THEN RAISE EXCEPTION 'Messaging is blocked' USING ERRCODE='42501'; END IF;
 IF NOT public.conversation_open(r.id) THEN RAISE EXCEPTION 'Messaging window is closed' USING ERRCODE='23514'; END IF;
 IF char_length(content)>4000 OR (content='' AND cardinality(paths)=0) OR cardinality(paths)>3
  OR (SELECT count(DISTINCT u.path) FROM public.message_uploads u
   JOIN storage.objects o ON o.bucket_id='conversation-attachments' AND o.name=u.path
   WHERE u.path=ANY(paths) AND u.order_id=r.id AND u.uploader_id=auth.uid() AND u.message_id IS NULL)<>cardinality(paths)
  THEN RAISE EXCEPTION 'Invalid message' USING ERRCODE='22023'; END IF;
 INSERT INTO public.order_conversations(order_id) VALUES(r.id) ON CONFLICT DO NOTHING;
 INSERT INTO public.order_messages(order_id,sender_id,client_message_id,body,attachment_paths)
  VALUES(r.id,auth.uid(),p_client_message_id,content,paths) RETURNING * INTO m;
 UPDATE public.message_uploads SET message_id=m.id WHERE path=ANY(paths);
 recipient:=CASE WHEN r.customer_id=auth.uid()
  THEN (SELECT owner_id FROM public.businesses WHERE id=r.business_id) ELSE r.customer_id END;
 INSERT INTO public.notifications(recipient_id,order_id,message_id,kind,body)
  VALUES(recipient,r.id,m.id,'message','New order message') ON CONFLICT DO NOTHING;
 RETURN m;
END $$;

CREATE OR REPLACE FUNCTION public.mark_order_messages_read(p_order_id uuid,p_sequence bigint) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE seen bigint;
BEGIN
 IF NOT public.request_participant(p_order_id) THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 -- Never past the newest message, or later ones would arrive already read.
 SELECT max(sequence) INTO seen FROM public.order_messages WHERE order_id=p_order_id AND sequence<=p_sequence;
 IF seen IS NULL THEN RETURN; END IF;
 INSERT INTO public.order_message_cursors(order_id,user_id,last_sequence) VALUES(p_order_id,auth.uid(),seen)
 ON CONFLICT(order_id,user_id) DO UPDATE SET
  last_sequence=greatest(order_message_cursors.last_sequence,excluded.last_sequence),updated_at=now();
END $$;

CREATE FUNCTION public.unread_order_messages(p_order_id uuid) RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT count(*)::integer FROM public.order_messages m WHERE m.order_id=p_order_id AND m.sender_id<>auth.uid()
  AND m.sequence>coalesce((SELECT c.last_sequence FROM public.order_message_cursors c
   WHERE c.order_id=p_order_id AND c.user_id=auth.uid()),0)
$$;

-- Newest conversation first; p_before is the last_sequence of the last row seen.
CREATE FUNCTION public.list_conversations(p_before bigint DEFAULT NULL,p_limit integer DEFAULT 30)
RETURNS TABLE(order_id uuid,other_name text,product_name text,status text,last_sequence bigint,
 last_body text,last_photos integer,last_mine boolean,last_at timestamptz,unread integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in required' USING ERRCODE='42501'; END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
 RETURN QUERY SELECT r.id,
   CASE WHEN r.customer_id=auth.uid() THEN r.snapshot->>'business_name' ELSE r.snapshot->>'contact_name' END,
   r.snapshot->>'product_name',r.status,m.sequence,left(m.body,200),cardinality(m.attachment_paths),
   m.sender_id=auth.uid(),m.created_at,public.unread_order_messages(r.id)
  FROM public.order_requests r
  JOIN LATERAL(SELECT x.* FROM public.order_messages x WHERE x.order_id=r.id ORDER BY x.sequence DESC LIMIT 1) m ON true
  WHERE (r.customer_id=auth.uid() OR r.business_id IN(SELECT b.id FROM public.businesses b WHERE b.owner_id=auth.uid()))
   AND (p_before IS NULL OR m.sequence<p_before)
  ORDER BY m.sequence DESC LIMIT p_limit;
END $$;

-- Heading and state of one conversation, also before its first message.
CREATE FUNCTION public.conversation_details(p_order_id uuid) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; other uuid;
BEGIN
 SELECT * INTO r FROM public.order_requests WHERE id=p_order_id AND source='app' AND public.request_participant(id);
 IF r.id IS NULL THEN RAISE EXCEPTION 'Conversation unavailable' USING ERRCODE='42501'; END IF;
 other:=CASE WHEN r.customer_id=auth.uid()
  THEN (SELECT owner_id FROM public.businesses WHERE id=r.business_id) ELSE r.customer_id END;
 RETURN jsonb_build_object('other_name',
   CASE WHEN r.customer_id=auth.uid() THEN r.snapshot->>'business_name' ELSE r.snapshot->>'contact_name' END,
  'product_name',r.snapshot->>'product_name','reference',r.reference,'status',r.status,
  'can_send',public.conversation_open(r.id),
  'blocked_by_me',EXISTS(SELECT 1 FROM public.user_blocks WHERE blocker_id=auth.uid() AND blocked_id=other),
  'unread',public.unread_order_messages(r.id));
END $$;

-- Numbers for the badges in the navigation bar.
CREATE FUNCTION public.unread_counts() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('messages',(SELECT count(*) FROM public.order_messages m
  JOIN public.order_requests r ON r.id=m.order_id
  LEFT JOIN public.order_message_cursors c ON c.order_id=m.order_id AND c.user_id=auth.uid()
  WHERE m.sender_id<>auth.uid() AND m.sequence>coalesce(c.last_sequence,0)
   AND (r.customer_id=auth.uid() OR r.business_id IN(SELECT b.id FROM public.businesses b WHERE b.owner_id=auth.uid()))))
$$;

REVOKE ALL ON FUNCTION public.conversation_open(uuid),public.new_message_upload(uuid,text),public.discard_message_upload(text),
 public.message_object_access(text,text),public.unread_order_messages(uuid),public.list_conversations(bigint,integer),
 public.conversation_details(uuid),public.unread_counts() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.new_message_upload(uuid,text),public.discard_message_upload(text),
 public.message_object_access(text,text),public.list_conversations(bigint,integer),
 public.conversation_details(uuid),public.unread_counts() TO authenticated;

-- New messages reach open apps through Supabase Realtime, which applies the
-- read policy above to every listener. The publication only exists on Supabase.
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_publication WHERE pubname='supabase_realtime')
  THEN ALTER PUBLICATION supabase_realtime ADD TABLE public.order_messages; END IF;
END $$;
COMMIT;
