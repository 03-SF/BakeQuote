BEGIN;
-- Faults found by scripts/verify_journey.py against real accounts:
--  1. Advances and the day view used the first estimate, not the agreed quote.
--  2. The day view listed pending, declined, withdrawn and cancelled orders.
--  3. Manual orders had no bakery name or timezone, which the app needs.
--  4. A manual order could never be cancelled, so it held its slot forever.

-- The price that currently applies. The snapshot stays as first requested.
ALTER TABLE public.order_requests ADD COLUMN total_paisa bigint;
UPDATE public.order_requests r SET total_paisa=coalesce(
  (SELECT (q.estimate->>'total_paisa')::bigint FROM public.request_quotes q
    WHERE q.order_id=r.id AND q.version=r.current_quote_version),
  (r.snapshot->'estimate'->>'total_paisa')::bigint);

UPDATE public.order_requests r SET snapshot=jsonb_strip_nulls(jsonb_build_object(
    'business_name',b.name,'business_code',b.code,
    'timezone',(SELECT s.timezone FROM public.availability_settings s WHERE s.business_id=b.id)))||r.snapshot
  FROM public.businesses b WHERE b.id=r.business_id AND r.source='manual';

CREATE FUNCTION public.complete_new_order() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
  IF NEW.source='manual' THEN
    SELECT jsonb_strip_nulls(jsonb_build_object('business_name',b.name,'business_code',b.code,'timezone',s.timezone))||NEW.snapshot
      INTO NEW.snapshot FROM public.businesses b
      LEFT JOIN public.availability_settings s ON s.business_id=b.id WHERE b.id=NEW.business_id;
  END IF;
  NEW.total_paisa:=(NEW.snapshot->'estimate'->>'total_paisa')::bigint;
  RETURN NEW;
END $$;
REVOKE ALL ON FUNCTION public.complete_new_order() FROM PUBLIC,anon,authenticated;
CREATE TRIGGER complete_new_order BEFORE INSERT ON public.order_requests
  FOR EACH ROW EXECUTE FUNCTION public.complete_new_order();
ALTER TABLE public.order_requests ALTER COLUMN total_paisa SET NOT NULL;

CREATE OR REPLACE FUNCTION public.revise_order_quote(
  p_order_id uuid,
  p_expected_version integer,
  p_estimate jsonb,
  p_reason text
) RETURNS public.request_quotes
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; q public.request_quotes;
  next_version integer;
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
    OR (p_estimate->>'total_paisa')::bigint <= 0
    OR p_reason IS NULL OR char_length(btrim(p_reason)) NOT BETWEEN 1 AND 1000
    THEN RAISE EXCEPTION 'Invalid quote' USING ERRCODE='22023'; END IF;
  next_version := r.current_quote_version + 1;
  INSERT INTO public.request_quotes(order_id,version,estimate,reason,actor_id)
    VALUES (r.id,next_version,p_estimate,btrim(p_reason),auth.uid())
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

CREATE OR REPLACE FUNCTION public.record_order_advance(
  p_order_id uuid,
  p_amount_paisa bigint
) RETURNS public.order_advances
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE a public.order_advances; r public.order_requests;
BEGIN
  SELECT * INTO r FROM public.order_requests WHERE id=p_order_id
    AND EXISTS (SELECT 1 FROM public.businesses b WHERE b.id=business_id AND b.owner_id=auth.uid())
    FOR UPDATE;
  IF r.id IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
  IF p_amount_paisa IS NULL OR p_amount_paisa<0 OR p_amount_paisa>r.total_paisa
    THEN RAISE EXCEPTION 'Advance cannot exceed final price' USING ERRCODE='22023'; END IF;
  INSERT INTO public.order_advances(order_id,amount_paisa,recorded_by)
    VALUES(r.id,p_amount_paisa,auth.uid())
  ON CONFLICT(order_id) DO UPDATE SET amount_paisa=excluded.amount_paisa,
    recorded_by=excluded.recorded_by, recorded_at=now()
  RETURNING * INTO a;
  RETURN a;
END $$;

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
  SELECT coalesce(jsonb_agg(to_jsonb(r) ORDER BY r.due_at NULLS LAST, r.id),'[]'::jsonb)
    INTO due
    FROM public.order_requests r
    WHERE r.business_id=b.id AND (r.snapshot->>'service_date')::date=day
      AND r.status IN ('confirmed','baking','decorating','ready','delivered');
  SELECT count(*)::integer INTO pending_count FROM public.order_requests r
    WHERE r.business_id=b.id AND r.status='pending';
  RETURN jsonb_build_object(
    'configured',true,'active',b.onboarding_complete,'timezone',s.timezone,'date',day,
    'orders',due,'pending',pending_count
  );
END $$;

-- Manual orders have no customer to ask for a cancellation, so the owner
-- cancels directly. App orders keep the request-and-approve flow.
CREATE FUNCTION public.cancel_manual_order(p_order_id uuid,p_expected_version bigint,p_operation_id uuid)
RETURNS public.order_requests LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE r public.order_requests; previous public.order_operations;
 input jsonb:=jsonb_build_object('expected_version',p_expected_version);
BEGIN
 SELECT * INTO r FROM public.order_requests WHERE id=p_order_id
  AND EXISTS(SELECT 1 FROM public.businesses b WHERE b.id=business_id AND b.owner_id=auth.uid()) FOR UPDATE;
 IF r.id IS NULL THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_operation_id IS NULL THEN RAISE EXCEPTION 'Operation ID required' USING ERRCODE='22023'; END IF;
 SELECT * INTO previous FROM public.order_operations WHERE operation_id=p_operation_id;
 IF FOUND THEN
  IF previous.order_id IS DISTINCT FROM r.id OR previous.actor_id IS DISTINCT FROM auth.uid()
   OR previous.command IS DISTINCT FROM 'manual_cancel' OR previous.operation_input IS DISTINCT FROM input
   THEN RAISE EXCEPTION 'Operation ID conflict' USING ERRCODE='40001'; END IF;
  RETURN r;
 END IF;
 IF p_expected_version IS NULL OR p_expected_version<>r.version THEN RAISE EXCEPTION 'Version conflict' USING ERRCODE='40001'; END IF;
 IF r.source<>'manual' OR r.status NOT IN ('confirmed','baking')
  THEN RAISE EXCEPTION 'Cancellation unavailable' USING ERRCODE='23514'; END IF;
 UPDATE public.capacity_allocations SET status='cancelled' WHERE order_id=r.id;
 UPDATE public.order_requests SET status='cancelled',version=version+1 WHERE id=r.id RETURNING * INTO r;
 INSERT INTO public.order_events(order_id,kind,actor_id) VALUES(r.id,'cancelled',auth.uid());
 INSERT INTO public.order_operations(operation_id,order_id,command,result_status,actor_id,operation_input)
  VALUES(p_operation_id,r.id,'manual_cancel','cancelled',auth.uid(),input);
 RETURN r;
END $$;
REVOKE ALL ON FUNCTION public.cancel_manual_order(uuid,bigint,uuid) FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.cancel_manual_order(uuid,bigint,uuid) TO authenticated;
COMMIT;
