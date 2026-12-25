BEGIN;
-- Phase 6: reviews on bakery pages, blocks that also stop new requests, a list
-- of blocked people, and a restricted place to handle reports.

-- Support operators. Only someone with direct database access can add one; no
-- app function writes here. See docs/support-guide.md.
CREATE TABLE public.operators(
 user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
 added_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE public.account_suspensions(
 user_id uuid PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
 created_at timestamptz NOT NULL DEFAULT now()
);
-- What an operator opened and did, and why.
CREATE TABLE public.operator_actions(
 id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
 report_id uuid NOT NULL REFERENCES public.order_reports(id) ON DELETE CASCADE,
 operator_id uuid REFERENCES auth.users(id) ON DELETE SET NULL,
 action text NOT NULL,
 note text NOT NULL DEFAULT '' CHECK(char_length(note)<=1000),
 created_at timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX operator_actions_report ON public.operator_actions(report_id,id);
ALTER TABLE public.operators ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.account_suspensions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.operator_actions ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.operators,public.account_suspensions,public.operator_actions FROM PUBLIC,anon,authenticated;

ALTER TABLE public.order_reviews ADD COLUMN hidden_at timestamptz,
 ADD COLUMN sequence bigint GENERATED ALWAYS AS IDENTITY;
CREATE UNIQUE INDEX order_reviews_page ON public.order_reviews(sequence);
ALTER TABLE public.order_reports ADD COLUMN sequence bigint GENERATED ALWAYS AS IDENTITY;
CREATE UNIQUE INDEX order_reports_page ON public.order_reports(sequence);
-- Kept apart from the reporter, whose account may later be deleted.
ALTER TABLE public.order_reports ADD COLUMN reporter_side text CHECK(reporter_side IN ('customer','baker'));
UPDATE public.order_reports v SET reporter_side=CASE WHEN v.reporter_id=r.customer_id THEN 'customer' ELSE 'baker' END
 FROM public.order_requests r WHERE r.id=v.order_id;
ALTER TABLE public.order_reports ALTER COLUMN reporter_side SET NOT NULL;

CREATE FUNCTION public.is_operator() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM public.operators WHERE user_id=auth.uid())
$$;
CREATE FUNCTION public.account_suspended(p_user_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT EXISTS(SELECT 1 FROM public.account_suspensions WHERE user_id=p_user_id)
$$;

-- A block, in either direction, or a suspended account stops new requests.
-- Orders that already exist continue.
CREATE FUNCTION public.refuse_unwanted_request() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE owner uuid;
BEGIN
 IF NEW.customer_id IS NULL THEN RETURN NEW; END IF;
 SELECT b.owner_id INTO owner FROM public.businesses b WHERE b.id=NEW.business_id;
 IF public.account_suspended(NEW.customer_id) OR public.account_suspended(owner)
  OR EXISTS(SELECT 1 FROM public.user_blocks WHERE (blocker_id=owner AND blocked_id=NEW.customer_id)
   OR (blocker_id=NEW.customer_id AND blocked_id=owner))
  THEN RAISE EXCEPTION 'Requests are not possible' USING ERRCODE='BQ001'; END IF;
 RETURN NEW;
END $$;
CREATE TRIGGER refuse_unwanted_request BEFORE INSERT ON public.order_requests
 FOR EACH ROW EXECUTE FUNCTION public.refuse_unwanted_request();
CREATE TRIGGER refuse_unwanted_draft BEFORE INSERT ON public.request_drafts
 FOR EACH ROW EXECUTE FUNCTION public.refuse_unwanted_request();

CREATE OR REPLACE FUNCTION public.conversation_open(p_order_id uuid) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT public.communication_participant(p_order_id) AND NOT public.account_suspended(auth.uid()) AND EXISTS(
  SELECT 1 FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id
  WHERE r.id=p_order_id AND r.status NOT IN ('declined','withdrawn','cancelled') AND r.customer_id IS NOT NULL AND b.owner_id IS NOT NULL)
$$;

-- Blocking also works in a closed order, or after the other person blocked first.
CREATE OR REPLACE FUNCTION public.block_order_participant(p_order_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE other uuid;
BEGIN
 SELECT CASE WHEN r.customer_id=auth.uid() THEN b.owner_id ELSE r.customer_id END INTO other
  FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id
  WHERE r.id=p_order_id AND r.source='app' AND public.request_participant(r.id);
 IF other IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 INSERT INTO public.user_blocks(blocker_id,blocked_id) VALUES(auth.uid(),other) ON CONFLICT DO NOTHING;
END $$;
CREATE FUNCTION public.list_blocked_people() RETURNS TABLE(user_id uuid,name text,blocked_at timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT ub.blocked_id,coalesce((SELECT CASE WHEN r.customer_id=auth.uid() THEN r.snapshot->>'business_name' ELSE r.snapshot->>'contact_name' END
   FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id
   WHERE (r.customer_id=auth.uid() AND b.owner_id=ub.blocked_id) OR (r.customer_id=ub.blocked_id AND b.owner_id=auth.uid())
   ORDER BY r.created_at DESC LIMIT 1),'Someone'),ub.created_at
 FROM public.user_blocks ub WHERE ub.blocker_id=auth.uid() ORDER BY ub.created_at DESC
$$;
CREATE FUNCTION public.unblock_person(p_user_id uuid) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 DELETE FROM public.user_blocks WHERE blocker_id=auth.uid() AND blocked_id=p_user_id
$$;

-- Reviews. The page never says who wrote one.
CREATE OR REPLACE FUNCTION public.public_business(p_code text) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('id',b.id,'code',b.code,'name',b.name,'description',b.description,
 'location',b.location,'image_path',b.image_path,'cover_path',b.cover_path,
 'pickup_enabled',b.pickup_enabled,'delivery_enabled',b.delivery_enabled,'minimum_paisa',b.minimum_paisa,
 'delivery_zones',(SELECT coalesce(jsonb_agg(jsonb_build_object('name',z.name,'fee_paisa',z.fee_paisa) ORDER BY z.id),'[]'::jsonb)
 FROM public.delivery_zones z WHERE z.business_id=b.id AND z.active AND b.delivery_enabled))
 ||(SELECT jsonb_build_object('review_count',count(*),'rating',round(avg(v.rating),1)) FROM public.order_reviews v
  JOIN public.order_requests r ON r.id=v.order_id WHERE r.business_id=b.id AND v.hidden_at IS NULL)
 FROM public.businesses b WHERE b.code=upper(trim(p_code)) AND b.onboarding_complete AND NOT public.account_suspended(b.owner_id)
$$;
CREATE FUNCTION public.bakery_reviews(p_code text,p_before bigint DEFAULT NULL,p_limit integer DEFAULT 10)
RETURNS TABLE(sequence bigint,rating integer,body text,product_name text,created_at timestamptz)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 50 THEN RAISE EXCEPTION 'Invalid page size' USING ERRCODE='22023'; END IF;
 RETURN QUERY SELECT v.sequence,v.rating,v.body,r.snapshot->>'product_name',v.created_at
  FROM public.order_reviews v JOIN public.order_requests r ON r.id=v.order_id JOIN public.businesses b ON b.id=r.business_id
  WHERE b.code=upper(trim(p_code)) AND b.onboarding_complete AND NOT public.account_suspended(b.owner_id) AND v.hidden_at IS NULL
   AND (p_before IS NULL OR v.sequence<p_before)
  ORDER BY v.sequence DESC LIMIT p_limit;
END $$;

CREATE OR REPLACE FUNCTION public.submit_order_review(p_order_id uuid,p_rating integer,p_body text DEFAULT '')
RETURNS public.order_reviews LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; v public.order_reviews; words text:=btrim(coalesce(p_body,''));
BEGIN
 SELECT * INTO r FROM public.order_requests WHERE id=p_order_id AND customer_id=auth.uid();
 IF r.id IS NULL OR r.source<>'app' OR r.status<>'delivered' THEN RAISE EXCEPTION 'Review unavailable' USING ERRCODE='23514'; END IF;
 INSERT INTO public.order_reviews(order_id,customer_id,rating,body) VALUES(r.id,auth.uid(),p_rating,words)
  ON CONFLICT(order_id) DO NOTHING RETURNING * INTO v;
 IF v.order_id IS NULL THEN
  -- The same review again is a retry after a lost reply.
  SELECT * INTO v FROM public.order_reviews WHERE order_id=r.id AND rating=p_rating AND body=words;
  IF v.order_id IS NULL THEN RAISE EXCEPTION 'Review already submitted' USING ERRCODE='23514'; END IF;
  RETURN v;
 END IF;
 INSERT INTO public.notifications(recipient_id,order_id,kind,body)
  SELECT b.owner_id,r.id,'reviewed',left(coalesce(r.snapshot->>'contact_name','A customer'),100)||' gave '||p_rating||' out of 5 for '||left(coalesce(r.snapshot->>'product_name','an order'),100)||'.'
  FROM public.businesses b WHERE b.id=r.business_id AND b.owner_id IS NOT NULL;
 RETURN v;
END $$;

-- Reporting also works after a block. One open report per person and order.
CREATE OR REPLACE FUNCTION public.report_order(p_order_id uuid,p_category text,p_body text)
RETURNS public.order_reports LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.order_reports; r public.order_requests;
BEGIN
 SELECT * INTO r FROM public.order_requests WHERE id=p_order_id AND source='app' AND public.request_participant(id) FOR UPDATE;
 IF r.id IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF EXISTS(SELECT 1 FROM public.order_reports WHERE order_id=p_order_id AND reporter_id=auth.uid() AND status<>'resolved')
  THEN RAISE EXCEPTION 'Already reported' USING ERRCODE='BQ002'; END IF;
 INSERT INTO public.order_reports(order_id,reporter_id,reporter_side,category,body)
  VALUES(p_order_id,auth.uid(),CASE WHEN r.customer_id=auth.uid() THEN 'customer' ELSE 'baker' END,p_category,btrim(p_body)) RETURNING * INTO v;
 INSERT INTO public.notifications(recipient_id,kind,body) SELECT user_id,'report','A new report is waiting.' FROM public.operators;
 RETURN v;
END $$;

-- The operator's side. Every function checks the operators table itself.
CREATE FUNCTION public.list_reports(p_resolved boolean DEFAULT false,p_before bigint DEFAULT NULL,p_limit integer DEFAULT 30)
RETURNS TABLE(id uuid,sequence bigint,category text,body text,created_at timestamptz,reference text,reporter text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT public.is_operator() THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100 THEN RAISE EXCEPTION 'Invalid page size' USING ERRCODE='22023'; END IF;
 RETURN QUERY SELECT v.id,v.sequence,v.category,v.body,v.created_at,r.reference,v.reporter_side
  FROM public.order_reports v JOIN public.order_requests r ON r.id=v.order_id
  WHERE (v.status='resolved')=coalesce(p_resolved,false) AND (p_before IS NULL OR v.sequence<p_before)
  ORDER BY v.sequence DESC LIMIT p_limit;
END $$;

-- Opens one report with what is needed to judge it. Addresses, phone numbers
-- and photos stay out, and each opening is written down.
CREATE FUNCTION public.report_details(p_report_id uuid) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.order_reports; r public.order_requests; owner uuid;
BEGIN
 IF NOT public.is_operator() THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 SELECT * INTO v FROM public.order_reports WHERE id=p_report_id;
 IF v.id IS NULL THEN RAISE EXCEPTION 'Report unavailable' USING ERRCODE='42501'; END IF;
 SELECT * INTO r FROM public.order_requests WHERE id=v.order_id;
 SELECT b.owner_id INTO owner FROM public.businesses b WHERE b.id=r.business_id;
 INSERT INTO public.operator_actions(report_id,operator_id,action) VALUES(v.id,auth.uid(),'opened');
 RETURN jsonb_build_object('id',v.id,'category',v.category,'body',v.body,'status',v.status,'created_at',v.created_at,
  'reporter',v.reporter_side,
  'reference',r.reference,'product_name',r.snapshot->>'product_name','order_status',r.status,
  'customer',jsonb_build_object('name',r.snapshot->>'contact_name','suspended',public.account_suspended(r.customer_id)),
  'baker',jsonb_build_object('name',r.snapshot->>'business_name','suspended',public.account_suspended(owner)),
  'review',(SELECT jsonb_build_object('rating',w.rating,'body',w.body,'hidden',w.hidden_at IS NOT NULL) FROM public.order_reviews w WHERE w.order_id=r.id),
  'messages',(SELECT coalesce(jsonb_agg(jsonb_build_object('from',CASE WHEN m.sender_id=r.customer_id THEN 'customer' ELSE 'baker' END,
    'body',m.body,'photos',cardinality(m.attachment_paths),'created_at',m.created_at) ORDER BY m.sequence),'[]')
   FROM (SELECT * FROM public.order_messages x WHERE x.order_id=r.id ORDER BY x.sequence DESC LIMIT 100) m),
  'actions',(SELECT coalesce(jsonb_agg(jsonb_build_object('action',a.action,'note',a.note,'created_at',a.created_at) ORDER BY a.id),'[]')
   FROM public.operator_actions a WHERE a.report_id=v.id AND a.action<>'opened'));
END $$;

CREATE FUNCTION public.act_on_report(p_report_id uuid,p_action text,p_note text) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE v public.order_reports; target uuid;
BEGIN
 IF NOT public.is_operator() THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_note IS NULL OR char_length(btrim(p_note)) NOT BETWEEN 1 AND 1000 THEN RAISE EXCEPTION 'Write a short note' USING ERRCODE='22023'; END IF;
 SELECT * INTO v FROM public.order_reports WHERE id=p_report_id FOR UPDATE;
 IF v.id IS NULL THEN RAISE EXCEPTION 'Report unavailable' USING ERRCODE='42501'; END IF;
 IF p_action IN ('resolve','reopen') THEN
  IF (v.status='resolved')=(p_action='resolve') THEN RETURN; END IF;
  UPDATE public.order_reports SET status=CASE p_action WHEN 'resolve' THEN 'resolved' ELSE 'open' END WHERE id=v.id;
  IF p_action='resolve' THEN
   INSERT INTO public.notifications(recipient_id,order_id,kind,body) SELECT v.reporter_id,v.order_id,'report_resolved','We looked at your report and closed it.' WHERE v.reporter_id IS NOT NULL;
  END IF;
 ELSIF p_action IN ('hide_review','show_review') THEN
  UPDATE public.order_reviews SET hidden_at=CASE p_action WHEN 'hide_review' THEN now() END WHERE order_id=v.order_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'No review' USING ERRCODE='23514'; END IF;
 ELSIF p_action IN ('suspend_customer','unsuspend_customer','suspend_baker','unsuspend_baker') THEN
  SELECT CASE WHEN p_action LIKE '%customer' THEN r.customer_id ELSE b.owner_id END INTO target
   FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id WHERE r.id=v.order_id;
  IF target IS NULL THEN RAISE EXCEPTION 'This account was deleted' USING ERRCODE='23514'; END IF;
  IF p_action LIKE 'unsuspend%' THEN DELETE FROM public.account_suspensions WHERE user_id=target;
  ELSIF EXISTS(SELECT 1 FROM public.operators WHERE user_id=target) THEN RAISE EXCEPTION 'Operators cannot be suspended' USING ERRCODE='23514';
  ELSE INSERT INTO public.account_suspensions(user_id) VALUES(target) ON CONFLICT DO NOTHING; END IF;
  IF FOUND THEN
   INSERT INTO public.notifications(recipient_id,kind,body) VALUES(target,'account',CASE WHEN p_action LIKE 'unsuspend%'
    THEN 'Your account works normally again.'
    ELSE 'Your account is suspended after a report. You cannot send messages or have new requests. Your current orders continue.' END);
  END IF;
 ELSE RAISE EXCEPTION 'Invalid action' USING ERRCODE='22023'; END IF;
 INSERT INTO public.operator_actions(report_id,operator_id,action,note) VALUES(v.id,auth.uid(),p_action,btrim(p_note));
END $$;

REVOKE ALL ON FUNCTION public.is_operator(),public.account_suspended(uuid),public.refuse_unwanted_request(),
 public.list_blocked_people(),public.unblock_person(uuid),public.bakery_reviews(text,bigint,integer),
 public.list_reports(boolean,bigint,integer),public.report_details(uuid),public.act_on_report(uuid,text,text) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.is_operator(),public.list_blocked_people(),public.unblock_person(uuid),
 public.bakery_reviews(text,bigint,integer),public.list_reports(boolean,bigint,integer),
 public.report_details(uuid),public.act_on_report(uuid,text,text) TO authenticated;
COMMIT;
