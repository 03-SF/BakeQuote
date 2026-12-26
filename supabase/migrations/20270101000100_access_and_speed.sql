-- Phase 8: findings of the security review and the speed measurements.

-- These two only answer questions about the caller's own orders, so signed-out
-- visitors never needed them.
REVOKE ALL ON FUNCTION public.communication_participant(uuid) FROM public,anon;
REVOKE ALL ON FUNCTION public.order_participant(uuid) FROM public,anon;
GRANT EXECUTE ON FUNCTION public.communication_participant(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.order_participant(uuid) TO authenticated;

-- Both functions below walked every message of every order the caller has. They
-- return exactly what they returned before; only the way there is shorter.
CREATE OR REPLACE FUNCTION public.unread_counts() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('messages',(
   SELECT coalesce(sum(u.unread),0)::bigint FROM (
     SELECT r.id FROM public.order_requests r WHERE r.customer_id=(SELECT auth.uid())
     UNION
     SELECT r.id FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id WHERE b.owner_id=(SELECT auth.uid())) mine
    LEFT JOIN public.order_message_cursors c ON c.order_id=mine.id AND c.user_id=(SELECT auth.uid())
    CROSS JOIN LATERAL(SELECT count(*) unread FROM public.order_messages m
     WHERE m.order_id=mine.id AND m.sequence>coalesce(c.last_sequence,0) AND m.sender_id<>(SELECT auth.uid())) u),
  'notifications',(SELECT count(*) FROM public.notifications n
   WHERE n.recipient_id=(SELECT auth.uid()) AND n.read_at IS NULL AND n.kind<>'message'))
$$;

CREATE OR REPLACE FUNCTION public.list_conversations(p_before bigint DEFAULT NULL,p_limit integer DEFAULT 30)
RETURNS TABLE(order_id uuid,other_name text,product_name text,status text,last_sequence bigint,last_body text,
 last_photos integer,last_mine boolean,last_at timestamptz,unread integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=auth.uid();
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Sign in required' USING ERRCODE='42501'; END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
 -- Choose the page first; names, texts and unread numbers are read for that page only.
 RETURN QUERY WITH page AS MATERIALIZED (
   SELECT mine.id,x.newest FROM (
     SELECT r.id FROM public.order_requests r WHERE r.customer_id=me
     UNION
     SELECT r.id FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id WHERE b.owner_id=me) mine
    CROSS JOIN LATERAL(SELECT max(m.sequence) newest FROM public.order_messages m WHERE m.order_id=mine.id) x
    WHERE x.newest IS NOT NULL AND (p_before IS NULL OR x.newest<p_before)
    ORDER BY x.newest DESC LIMIT p_limit)
  SELECT r.id,CASE WHEN r.customer_id=me THEN r.snapshot->>'business_name' ELSE r.snapshot->>'contact_name' END,
   r.snapshot->>'product_name',r.status,m.sequence,left(m.body,200),cardinality(m.attachment_paths),
   m.sender_id=me,m.created_at,public.unread_order_messages(r.id)
  FROM page p JOIN public.order_requests r ON r.id=p.id JOIN public.order_messages m ON m.sequence=p.newest
  ORDER BY p.newest DESC;
END $$;
