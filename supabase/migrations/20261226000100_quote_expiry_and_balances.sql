BEGIN;
-- ORD-9: a baker's quote is valid through a bakery-local date (3 days unless
-- the baker chooses otherwise) and never outlasts the day the order is due.
-- The first estimate, and quotes sent before this migration, do not expire.
-- SQLSTATE BQ001 means "this quote has expired". Expiry only stops new
-- agreement: once the customer has agreed in time, the baker may still confirm.
ALTER TABLE public.request_quotes
  ADD COLUMN valid_until date,
  ADD COLUMN expires_at timestamptz,
  ADD CONSTRAINT request_quotes_expiry_pair CHECK ((valid_until IS NULL)=(expires_at IS NULL));

DROP FUNCTION public.revise_order_quote(uuid,integer,jsonb,text);
CREATE FUNCTION public.revise_order_quote(
  p_order_id uuid,
  p_expected_version integer,
  p_estimate jsonb,
  p_reason text,
  p_valid_days integer DEFAULT 3
) RETURNS public.request_quotes
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; q public.request_quotes;
  next_version integer; zone text; today date; service_day date; last_day date;
BEGIN
  SELECT * INTO r FROM public.order_requests
    WHERE id=p_order_id
      AND EXISTS (SELECT 1 FROM public.businesses b
                  WHERE b.id=business_id AND b.owner_id=auth.uid())
    FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'Order is no longer pending' USING ERRCODE='23514'; END IF;
  IF p_expected_version IS NULL OR p_expected_version <> r.current_quote_version
    THEN RAISE EXCEPTION 'Quote changed' USING ERRCODE='40001'; END IF;
  IF jsonb_typeof(p_estimate) IS DISTINCT FROM 'object'
    OR (p_estimate->>'total_paisa')::bigint IS NULL
    OR (p_estimate->>'total_paisa')::bigint NOT BETWEEN 1 AND 9007199254740991
    OR p_reason IS NULL OR char_length(btrim(p_reason)) NOT BETWEEN 1 AND 1000
    THEN RAISE EXCEPTION 'Invalid quote' USING ERRCODE='22023'; END IF;
  IF p_valid_days IS NULL OR p_valid_days NOT BETWEEN 1 AND 30
    THEN RAISE EXCEPTION 'A quote can be valid for 1 to 30 days' USING ERRCODE='22023'; END IF;
  SELECT s.timezone INTO zone FROM public.availability_settings s WHERE s.business_id=r.business_id;
  zone := coalesce(zone,r.snapshot->>'timezone','UTC');
  today := (now() AT TIME ZONE zone)::date;
  service_day := (r.snapshot->>'service_date')::date;
  IF service_day < today
    THEN RAISE EXCEPTION 'The requested date has passed. Decline this request instead.' USING ERRCODE='22023'; END IF;
  last_day := least(today+p_valid_days,service_day);
  next_version := r.current_quote_version + 1;
  INSERT INTO public.request_quotes(order_id,version,estimate,reason,actor_id,valid_until,expires_at)
    VALUES (r.id,next_version,p_estimate,btrim(p_reason),auth.uid(),
            last_day,(last_day+1)::timestamp AT TIME ZONE zone)
    RETURNING * INTO q;
  UPDATE public.order_requests
    SET current_quote_version=next_version,
        total_paisa=(p_estimate->>'total_paisa')::bigint, agreed_quote_version=NULL,
        agreement_basis=NULL, agreement_message_id=NULL, version=version+1
    WHERE id=r.id;
  INSERT INTO public.order_events(order_id,kind,actor_id)
    VALUES (r.id,'quote_revised',auth.uid());
  RETURN q;
END $$;
REVOKE ALL ON FUNCTION public.revise_order_quote(uuid,integer,jsonb,text,integer) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.revise_order_quote(uuid,integer,jsonb,text,integer) TO authenticated;

-- Same as before, plus the expiry check.
CREATE OR REPLACE FUNCTION public.record_order_agreement(
  p_order_id uuid,
  p_quote_version integer,
  p_basis text,
  p_message_id uuid DEFAULT NULL
) RETURNS public.order_requests
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; q public.request_quotes;
BEGIN
  SELECT * INTO r FROM public.order_requests
    WHERE id=p_order_id AND customer_id=auth.uid() FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
  IF r.status <> 'pending' THEN RAISE EXCEPTION 'Order is no longer pending' USING ERRCODE='23514'; END IF;
  SELECT * INTO q FROM public.request_quotes
    WHERE order_id=r.id AND version=p_quote_version;
  IF q.order_id IS NULL OR p_quote_version <> r.current_quote_version
    THEN RAISE EXCEPTION 'Quote changed' USING ERRCODE='40001'; END IF;
  IF q.expires_at <= now()
    THEN RAISE EXCEPTION 'Quote expired' USING ERRCODE='BQ001'; END IF;
  IF p_basis IS NULL OR char_length(btrim(p_basis)) NOT BETWEEN 1 AND 1000
    THEN RAISE EXCEPTION 'Agreement basis required' USING ERRCODE='22023'; END IF;
  IF p_message_id IS NOT NULL AND NOT EXISTS (
    SELECT 1 FROM public.request_events e
    WHERE e.id=p_message_id AND e.order_id=r.id
  ) THEN RAISE EXCEPTION 'Message does not belong to order' USING ERRCODE='42501'; END IF;
  INSERT INTO public.order_agreements
    (order_id,quote_version,basis,referenced_message_id,recorded_by)
    VALUES (r.id,p_quote_version,btrim(p_basis),p_message_id,auth.uid())
    ON CONFLICT (order_id) DO UPDATE SET quote_version=excluded.quote_version,
      basis=excluded.basis, referenced_message_id=excluded.referenced_message_id,
      recorded_by=excluded.recorded_by, recorded_at=now();
  UPDATE public.order_requests
    SET agreed_quote_version=p_quote_version, agreement_basis=btrim(p_basis),
        agreement_message_id=p_message_id, version=version+1
    WHERE id=r.id RETURNING * INTO r;
  INSERT INTO public.order_events(order_id,kind,actor_id)
    VALUES (r.id,'quote_agreed',auth.uid());
  RETURN r;
END $$;

-- OPS-4: the day view also returns what has been received for each order.
CREATE OR REPLACE FUNCTION public.baker_today(
  p_business_id uuid,
  p_date date DEFAULT NULL
) RETURNS jsonb
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE b public.businesses; s public.availability_settings; day date;
  due jsonb; pending_count integer;
BEGIN
  SELECT * INTO b FROM public.businesses
    WHERE id=p_business_id AND owner_id=auth.uid();
  IF b.id IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
  SELECT * INTO s FROM public.availability_settings WHERE business_id=b.id;
  IF s.business_id IS NULL THEN
    RETURN jsonb_build_object('configured',false,'active',b.onboarding_complete,'orders','[]'::jsonb,'pending',0);
  END IF;
  day := coalesce(p_date,(now() AT TIME ZONE s.timezone)::date);
  SELECT coalesce(jsonb_agg(to_jsonb(r)||jsonb_build_object('advance_paisa',coalesce(a.amount_paisa,0))
      ORDER BY r.due_at NULLS LAST, r.id),'[]'::jsonb)
    INTO due
    FROM public.order_requests r LEFT JOIN public.order_advances a ON a.order_id=r.id
    WHERE r.business_id=b.id AND (r.snapshot->>'service_date')::date=day
      AND r.status IN ('confirmed','baking','decorating','ready','delivered');
  SELECT count(*)::integer INTO pending_count FROM public.order_requests r
    WHERE r.business_id=b.id AND r.status='pending';
  RETURN jsonb_build_object(
    'configured',true,'active',b.onboarding_complete,'timezone',s.timezone,'date',day,
    'orders',due,'pending',pending_count
  );
END $$;
COMMIT;
