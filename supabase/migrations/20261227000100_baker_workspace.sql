BEGIN;
-- Phase 3: find any order quickly, see what is due on a date, reuse contacts.

-- The service date as text (YYYY-MM-DD), so it can be sorted and indexed.
ALTER TABLE public.order_requests ADD COLUMN service_day text
  GENERATED ALWAYS AS (coalesce(snapshot->>'service_date','')) STORED;
CREATE INDEX requests_business_day ON public.order_requests(business_id,service_day,created_at,id);
CREATE INDEX requests_customer_day ON public.order_requests(customer_id,service_day,created_at,id);

-- New orders get a reference people can read out, such as BQ-7KM4-X2PD.
-- Letters and digits that look alike (0/O, 1/I/L) are left out. A reference is
-- a label, never proof of access.
CREATE FUNCTION public.new_order_reference() RETURNS text
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path='' AS $$
DECLARE letters constant text:='23456789ABCDEFGHJKMNPQRSTUVWXYZ'; bytes bytea; made text; i integer;
BEGIN
 LOOP
  bytes:=uuid_send(gen_random_uuid()); made:='BQ-';
  -- Bytes 6 to 9 hold fixed UUID bits, so skip them.
  FOREACH i IN ARRAY ARRAY[0,1,2,3,4,5,10,11] LOOP
   IF i=4 THEN made:=made||'-'; END IF;
   made:=made||substr(letters,1+get_byte(bytes,i)%31,1);
  END LOOP;
  EXIT WHEN NOT EXISTS(SELECT 1 FROM public.order_requests WHERE reference=made);
 END LOOP;
 RETURN made;
END $$;
REVOKE ALL ON FUNCTION public.new_order_reference() FROM PUBLIC,anon,authenticated;
ALTER TABLE public.order_requests ALTER COLUMN reference SET DEFAULT public.new_order_reference();

-- One list for both sides: a bakery's orders for its owner, or the caller's own
-- requests when no bakery is given. p_after is the last order of the page before.
CREATE FUNCTION public.list_orders(
 p_business_id uuid DEFAULT NULL,
 p_statuses text[] DEFAULT NULL,
 p_search text DEFAULT '',
 p_date date DEFAULT NULL,
 p_sort text DEFAULT 'soonest',
 p_after uuid DEFAULT NULL,
 p_limit integer DEFAULT 20
) RETURNS SETOF public.order_requests
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE a public.order_requests; q text:=lower(btrim(coalesce(p_search,'')));
 code text; digits text:='';
BEGIN
 IF auth.uid() IS NULL OR (p_business_id IS NOT NULL AND NOT EXISTS(
  SELECT 1 FROM public.businesses WHERE id=p_business_id AND owner_id=auth.uid()))
  THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_sort IS NULL OR p_sort NOT IN ('soonest','latest','newest') OR char_length(q)>100
  OR p_limit IS NULL OR p_limit NOT BETWEEN 1 AND 100
  THEN RAISE EXCEPTION 'Invalid search' USING ERRCODE='22023'; END IF;
 IF p_after IS NOT NULL THEN
  SELECT * INTO a FROM public.order_requests r WHERE r.id=p_after
   AND CASE WHEN p_business_id IS NULL THEN r.customer_id=auth.uid() ELSE r.business_id=p_business_id END;
  IF a.id IS NULL THEN RAISE EXCEPTION 'Invalid page' USING ERRCODE='22023'; END IF;
 END IF;
 code:=replace(q,'-','');
 -- 0300... and +92300... are the same phone: compare without leading zeros,
 -- and by the last 10 digits when a country code was typed.
 IF q ~ '^[0-9+() -]+$' THEN digits:=right(ltrim(regexp_replace(q,'[^0-9]','','g'),'0'),10); END IF;
 RETURN QUERY SELECT r.* FROM public.order_requests r
 WHERE CASE WHEN p_business_id IS NULL THEN r.customer_id=auth.uid() ELSE r.business_id=p_business_id END
  AND (p_statuses IS NULL OR r.status=ANY(p_statuses))
  AND (p_date IS NULL OR r.service_day=p_date::text)
  AND (q=''
   OR position(q IN lower(coalesce(r.snapshot->>'product_name','')))>0
   OR (code<>'' AND position(code IN lower(replace(r.reference,'-','')))>0)
   OR (p_business_id IS NULL AND position(q IN lower(coalesce(r.snapshot->>'business_name','')))>0)
   OR (p_business_id IS NOT NULL AND position(q IN lower(coalesce(r.snapshot->>'contact_name','')))>0)
   OR (char_length(digits)>=3 AND position(digits IN regexp_replace(coalesce(r.snapshot->>'phone',''),'[^0-9]','','g'))>0))
  AND (p_after IS NULL OR CASE p_sort
   WHEN 'soonest' THEN (r.service_day,r.created_at,r.id)>(a.service_day,a.created_at,a.id)
   WHEN 'latest' THEN (r.service_day,r.created_at,r.id)<(a.service_day,a.created_at,a.id)
   ELSE (r.created_at,r.id)<(a.created_at,a.id) END)
 ORDER BY
  CASE WHEN p_sort='soonest' THEN r.service_day END,
  CASE WHEN p_sort='soonest' THEN r.created_at END,
  CASE WHEN p_sort='soonest' THEN r.id END,
  CASE WHEN p_sort='latest' THEN r.service_day END DESC,
  r.created_at DESC, r.id DESC
 LIMIT p_limit;
END $$;

-- Orders per date for the baker's calendar. Only dates with orders are returned.
CREATE FUNCTION public.baker_order_days(p_business_id uuid,p_start date,p_days integer)
RETURNS TABLE(day text,booked integer,pending integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.businesses WHERE id=p_business_id AND owner_id=auth.uid())
  THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_start IS NULL OR p_days IS NULL OR p_days NOT BETWEEN 1 AND 62
  THEN RAISE EXCEPTION 'Invalid range' USING ERRCODE='22023'; END IF;
 RETURN QUERY SELECT r.service_day,
   (count(*) FILTER(WHERE r.status<>'pending'))::integer,(count(*) FILTER(WHERE r.status='pending'))::integer
  FROM public.order_requests r
  WHERE r.business_id=p_business_id AND r.service_day>=p_start::text AND r.service_day<(p_start+p_days)::text
   AND r.status IN ('pending','confirmed','baking','decorating','ready','delivered')
  GROUP BY r.service_day ORDER BY r.service_day;
END $$;

-- Same as before, plus the due time in the bakery's own timezone.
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
  SELECT coalesce(jsonb_agg(to_jsonb(r)||jsonb_build_object('advance_paisa',coalesce(a.amount_paisa,0),
      'due_time',to_char(r.due_at AT TIME ZONE s.timezone,'HH24:MI'))
      ORDER BY r.due_at NULLS LAST, r.id),'[]'::jsonb)
    INTO due
    FROM public.order_requests r LEFT JOIN public.order_advances a ON a.order_id=r.id
    WHERE r.business_id=b.id AND r.service_day=day::text
      AND r.status IN ('confirmed','baking','decorating','ready','delivered');
  SELECT count(*)::integer INTO pending_count FROM public.order_requests r
    WHERE r.business_id=b.id AND r.status='pending';
  RETURN jsonb_build_object(
    'configured',true,'active',b.onboarding_complete,'timezone',s.timezone,'date',day,
    'orders',due,'pending',pending_count
  );
END $$;

-- Contacts. The old function replaced a contact's private notes whenever the
-- same phone number was saved again, so it is gone.
DROP FUNCTION public.upsert_baker_contact(uuid,text,text,text);

CREATE FUNCTION public.find_baker_contacts(p_business_id uuid,p_search text DEFAULT '')
RETURNS SETOF public.baker_contacts
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE q text:=lower(btrim(coalesce(p_search,''))); digits text:='';
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.businesses WHERE id=p_business_id AND owner_id=auth.uid())
  THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF char_length(q)>100 THEN RAISE EXCEPTION 'Invalid search' USING ERRCODE='22023'; END IF;
 IF q ~ '^[0-9+() -]+$' THEN digits:=right(ltrim(regexp_replace(q,'[^0-9]','','g'),'0'),10); END IF;
 RETURN QUERY SELECT c.* FROM public.baker_contacts c WHERE c.business_id=p_business_id
  AND (q='' OR position(q IN lower(c.display_name))>0 OR position(q IN lower(c.notes))>0
   OR (digits<>'' AND position(digits IN c.phone_normalized)>0))
  ORDER BY lower(c.display_name),c.id LIMIT 100;
END $$;

CREATE FUNCTION public.save_baker_contact(p_business_id uuid,p_id uuid,p_name text,p_phone text,p_notes text DEFAULT '')
RETURNS public.baker_contacts
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE c public.baker_contacts; normalized text:=regexp_replace(coalesce(p_phone,''),'[^0-9+]','','g');
BEGIN
 IF NOT EXISTS(SELECT 1 FROM public.businesses WHERE id=p_business_id AND owner_id=auth.uid())
  THEN RAISE EXCEPTION 'Access denied' USING ERRCODE='42501'; END IF;
 IF p_name IS NULL OR char_length(btrim(p_name)) NOT BETWEEN 1 AND 100
  THEN RAISE EXCEPTION 'Enter a name of up to 100 characters.' USING ERRCODE='22023'; END IF;
 IF char_length(normalized) NOT BETWEEN 3 AND 40
  THEN RAISE EXCEPTION 'Enter a phone number with at least 3 digits.' USING ERRCODE='22023'; END IF;
 IF char_length(coalesce(p_notes,''))>2000
  THEN RAISE EXCEPTION 'Notes can have up to 2000 characters.' USING ERRCODE='22023'; END IF;
 IF p_id IS NULL THEN
  INSERT INTO public.baker_contacts(business_id,phone_normalized,display_name,notes)
   VALUES(p_business_id,normalized,btrim(p_name),coalesce(p_notes,'')) RETURNING * INTO c;
 ELSE
  UPDATE public.baker_contacts SET phone_normalized=normalized,display_name=btrim(p_name),
   notes=coalesce(p_notes,''),updated_at=now()
   WHERE id=p_id AND business_id=p_business_id RETURNING * INTO c;
  IF c.id IS NULL THEN RAISE EXCEPTION 'This contact was deleted.' USING ERRCODE='22023'; END IF;
 END IF;
 RETURN c;
EXCEPTION WHEN unique_violation THEN
 RAISE EXCEPTION 'A contact with this phone number already exists.' USING ERRCODE='22023';
END $$;

CREATE FUNCTION public.delete_baker_contact(p_id uuid) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 DELETE FROM public.baker_contacts c USING public.businesses b
  WHERE c.id=p_id AND b.id=c.business_id AND b.owner_id=auth.uid();
END $$;

REVOKE ALL ON FUNCTION public.list_orders(uuid,text[],text,date,text,uuid,integer),public.baker_order_days(uuid,date,integer),
 public.find_baker_contacts(uuid,text),public.save_baker_contact(uuid,uuid,text,text,text),public.delete_baker_contact(uuid)
 FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.list_orders(uuid,text[],text,date,text,uuid,integer),public.baker_order_days(uuid,date,integer),
 public.find_baker_contacts(uuid,text),public.save_baker_contact(uuid,uuid,text,text,text),public.delete_baker_contact(uuid)
 TO authenticated;
COMMIT;
