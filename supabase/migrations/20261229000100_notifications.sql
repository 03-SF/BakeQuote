BEGIN;
-- Phase 5: tell each side about every important change to an order, inside the
-- app and, once Firebase is set up, by push.
--
-- Chat messages keep their own rows for push, but the notifications list
-- leaves them out: the Messages tab already shows them.

ALTER TABLE public.notifications ADD COLUMN sequence bigint GENERATED ALWAYS AS IDENTITY;
CREATE UNIQUE INDEX notifications_page ON public.notifications(recipient_id,sequence DESC);
CREATE INDEX notifications_unread ON public.notifications(recipient_id,order_id) WHERE read_at IS NULL;

-- Every order command already writes an event with its actor, in the same
-- transaction. The other person gets the notification.
CREATE FUNCTION public.notify_order_event() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; owner uuid; recipient uuid; words text;
 bakery text; customer text; product text; service text;
BEGIN
 SELECT * INTO r FROM public.order_requests WHERE id=NEW.order_id;
 IF r.source<>'app' OR r.customer_id IS NULL THEN RETURN NULL; END IF;
 SELECT b.owner_id INTO owner FROM public.businesses b WHERE b.id=r.business_id;
 bakery:=left(coalesce(r.snapshot->>'business_name','The bakery'),100);
 customer:=left(coalesce(r.snapshot->>'contact_name','The customer'),100);
 product:=left(coalesce(r.snapshot->>'product_name','your order'),100);
 service:=to_char((r.snapshot->>'service_date')::date,'FMDD Mon YYYY');
 words:=CASE NEW.kind
  WHEN 'requested' THEN 'New request from '||customer||': '||product||' for '||service||'.'
  WHEN 'quote_revised' THEN bakery||' sent you a price for '||product||'. Open it to agree.'
  WHEN 'quote_agreed' THEN customer||' agreed to your price for '||product||'. Confirm the order.'
  WHEN 'confirmed' THEN bakery||' confirmed your order: '||product||' for '||service||'.'
  WHEN 'status_baking' THEN bakery||' started baking '||product||'.'
  WHEN 'status_ready' THEN product||' from '||bakery||' is ready.'
  WHEN 'status_delivered' THEN product||' from '||bakery||' was handed over. You can leave a review.'
  WHEN 'status_declined' THEN bakery||' could not take your request for '||product||'.'
  WHEN 'status_withdrawn' THEN customer||' withdrew the request for '||product||'.'
  WHEN 'rescheduled' THEN bakery||' moved '||product||' to '||service||'.'
  WHEN 'cancellation_requested' THEN customer||' asked to cancel '||product||'.'
  WHEN 'cancelled' THEN 'Your order from '||bakery||' is cancelled: '||product||'.'
  WHEN 'cancellation_rejected' THEN bakery||' did not accept the cancellation of '||product||'. The order continues.'
 END;
 IF words IS NULL THEN RETURN NULL; END IF;
 recipient:=CASE WHEN NEW.kind IN ('requested','quote_agreed','status_withdrawn','cancellation_requested')
  THEN owner ELSE r.customer_id END;
 INSERT INTO public.notifications(recipient_id,order_id,kind,body) VALUES(recipient,r.id,NEW.kind,words);
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.notify_order_event() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER notify_order_event AFTER INSERT ON public.order_events
 FOR EACH ROW EXECUTE FUNCTION public.notify_order_event();
CREATE TRIGGER notify_request_event AFTER INSERT ON public.request_events
 FOR EACH ROW EXECUTE FUNCTION public.notify_order_event();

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
 -- One unread entry per conversation, however many messages arrive.
 DELETE FROM public.notifications n WHERE n.recipient_id=recipient AND n.order_id=r.id AND n.kind='message' AND n.read_at IS NULL;
 INSERT INTO public.notifications(recipient_id,order_id,message_id,kind,body)
  VALUES(recipient,r.id,m.id,'message','New message from '||left(coalesce(
   CASE WHEN r.customer_id=auth.uid() THEN r.snapshot->>'contact_name' ELSE r.snapshot->>'business_name' END,'BakeQuote'),100));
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
 UPDATE public.notifications n SET read_at=now() FROM public.order_messages m
  WHERE n.recipient_id=auth.uid() AND n.order_id=p_order_id AND n.read_at IS NULL AND m.id=n.message_id AND m.sequence<=seen;
END $$;

-- Marks the updates of one order as read, or all of them.
CREATE FUNCTION public.mark_notifications_read(p_order_id uuid DEFAULT NULL) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 UPDATE public.notifications SET read_at=now() WHERE recipient_id=auth.uid() AND read_at IS NULL
  AND kind<>'message' AND (p_order_id IS NULL OR order_id=p_order_id)
$$;

CREATE OR REPLACE FUNCTION public.unread_counts() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('messages',(SELECT count(*) FROM public.order_messages m
  JOIN public.order_requests r ON r.id=m.order_id
  LEFT JOIN public.order_message_cursors c ON c.order_id=m.order_id AND c.user_id=auth.uid()
  WHERE m.sender_id<>auth.uid() AND m.sequence>coalesce(c.last_sequence,0)
   AND (r.customer_id=auth.uid() OR r.business_id IN(SELECT b.id FROM public.businesses b WHERE b.owner_id=auth.uid()))),
  'notifications',(SELECT count(*) FROM public.notifications n
   WHERE n.recipient_id=auth.uid() AND n.read_at IS NULL AND n.kind<>'message'))
$$;

-- Push. A phone registers its token; each notification for someone with a
-- phone waits in the outbox until the send-push function delivers it.
CREATE TABLE public.push_devices(
 token text PRIMARY KEY CHECK(char_length(token) BETWEEN 20 AND 4096),
 user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
 platform text NOT NULL CHECK(platform IN ('android','ios')),
 updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX push_devices_user ON public.push_devices(user_id,updated_at DESC);
CREATE TABLE public.push_outbox(
 notification_id uuid PRIMARY KEY REFERENCES public.notifications(id) ON DELETE CASCADE,
 attempts integer NOT NULL DEFAULT 0,
 next_attempt_at timestamptz NOT NULL DEFAULT now(),
 created_at timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE public.push_devices ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.push_outbox ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.push_devices,public.push_outbox FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.register_push_device(p_token text,p_platform text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF auth.uid() IS NULL THEN RAISE EXCEPTION 'Sign in required' USING ERRCODE='42501'; END IF;
 -- One phone belongs to whoever signed in on it last.
 INSERT INTO public.push_devices(token,user_id,platform) VALUES(p_token,auth.uid(),p_platform)
 ON CONFLICT(token) DO UPDATE SET user_id=excluded.user_id,platform=excluded.platform,updated_at=now();
 DELETE FROM public.push_devices WHERE token IN(SELECT d.token FROM public.push_devices d
  WHERE d.user_id=auth.uid() ORDER BY d.updated_at DESC,d.token OFFSET 10);
END $$;

CREATE FUNCTION public.queue_push() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 INSERT INTO public.push_outbox(notification_id) SELECT NEW.id
  WHERE EXISTS(SELECT 1 FROM public.push_devices WHERE user_id=NEW.recipient_id);
 RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION public.queue_push() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER queue_push AFTER INSERT ON public.notifications
 FOR EACH ROW EXECUTE FUNCTION public.queue_push();

-- Takes waiting notifications for delivery. Two callers never take the same
-- one; a failed one is offered again later, five times at most.
CREATE FUNCTION public.claim_push_batch(p_limit integer DEFAULT 50)
RETURNS TABLE(notification_id uuid,title text,body text,kind text,order_id uuid,tokens text[])
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 -- Too late to be useful, already read, or tried too often.
 DELETE FROM public.push_outbox o USING public.notifications n WHERE n.id=o.notification_id
  AND (n.read_at IS NOT NULL OR o.created_at<now()-interval '1 day' OR (o.attempts>=5 AND o.next_attempt_at<=now()));
 RETURN QUERY WITH taken AS(
  UPDATE public.push_outbox o SET attempts=o.attempts+1,next_attempt_at=now()+interval '1 minute'*power(2,o.attempts)
   WHERE o.notification_id IN(SELECT w.notification_id FROM public.push_outbox w WHERE w.next_attempt_at<=now()
    ORDER BY w.created_at LIMIT least(greatest(coalesce(p_limit,50),1),500) FOR UPDATE SKIP LOCKED)
   RETURNING o.notification_id)
  SELECT n.id,CASE n.kind WHEN 'message' THEN 'New message' WHEN 'requested' THEN 'New request' ELSE 'Order update' END,
   n.body,n.kind,n.order_id,coalesce((SELECT array_agg(d.token) FROM public.push_devices d WHERE d.user_id=n.recipient_id),'{}')
  FROM taken t JOIN public.notifications n ON n.id=t.notification_id;
END $$;
CREATE FUNCTION public.finish_push(p_notification_id uuid,p_done boolean,p_dead_tokens text[] DEFAULT '{}') RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 DELETE FROM public.push_devices WHERE token=ANY(coalesce(p_dead_tokens,'{}'));
 IF p_done THEN DELETE FROM public.push_outbox WHERE notification_id=p_notification_id; END IF;
END $$;

REVOKE ALL ON FUNCTION public.mark_notifications_read(uuid),public.register_push_device(text,text),
 public.claim_push_batch(integer),public.finish_push(uuid,boolean,text[]) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.mark_notifications_read(uuid),public.register_push_device(text,text) TO authenticated;
-- Only the server function may read tokens. The role only exists on Supabase.
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN
  GRANT EXECUTE ON FUNCTION public.claim_push_batch(integer),public.finish_push(uuid,boolean,text[]) TO service_role;
 END IF;
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_publication WHERE pubname='supabase_realtime')
  THEN ALTER PUBLICATION supabase_realtime ADD TABLE public.notifications; END IF;
END $$;
COMMIT;
