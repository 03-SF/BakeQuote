BEGIN;
-- Phase 7: a person can delete their account. Their personal data goes, and the
-- other person keeps the order without it.
--
-- Everything in the database happens in one transaction. Files can only be
-- removed through the Storage API, so their names wait in file_removals for the
-- remove-files server function. deletion_requests, deletion_jobs and
-- request_account_deletion from the first attempt are not used.

ALTER TABLE public.businesses ALTER COLUMN owner_id DROP NOT NULL;
ALTER TABLE public.order_advances ALTER COLUMN recorded_by DROP NOT NULL;
ALTER TABLE public.order_agreements ALTER COLUMN recorded_by DROP NOT NULL;
ALTER TABLE public.order_cancellation_requests ALTER COLUMN requested_by DROP NOT NULL;
ALTER TABLE public.order_reports ALTER COLUMN reporter_id DROP NOT NULL;
ALTER TABLE public.order_reviews ALTER COLUMN customer_id DROP NOT NULL;

CREATE TABLE public.file_removals(
 bucket_id text NOT NULL,
 name text NOT NULL,
 attempts integer NOT NULL DEFAULT 0,
 next_attempt_at timestamptz NOT NULL DEFAULT now(),
 created_at timestamptz NOT NULL DEFAULT now(),
 PRIMARY KEY(bucket_id,name)
);
-- When each server function last came by.
CREATE TABLE public.server_jobs(name text PRIMARY KEY,last_run_at timestamptz NOT NULL);
ALTER TABLE public.file_removals ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.server_jobs ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.file_removals,public.server_jobs FROM PUBLIC,anon,authenticated;

CREATE FUNCTION public.claim_file_removals(p_limit integer DEFAULT 100) RETURNS TABLE(bucket_id text,name text)
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
BEGIN
 INSERT INTO public.server_jobs VALUES('remove-files',now()) ON CONFLICT ON CONSTRAINT server_jobs_pkey DO UPDATE SET last_run_at=now();
 -- A failed file is offered again, later each time, but never given up.
 RETURN QUERY UPDATE public.file_removals f SET attempts=f.attempts+1,next_attempt_at=now()+interval '1 minute'*power(2,least(f.attempts,10))
  WHERE (f.bucket_id,f.name) IN(SELECT w.bucket_id,w.name FROM public.file_removals w WHERE w.next_attempt_at<=now()
   ORDER BY w.created_at LIMIT least(greatest(coalesce(p_limit,100),1),500) FOR UPDATE SKIP LOCKED)
  RETURNING f.bucket_id,f.name;
END $$;
CREATE FUNCTION public.finish_file_removals(p_bucket_id text,p_names text[]) RETURNS void
LANGUAGE sql SECURITY DEFINER SET search_path='' AS $$
 DELETE FROM public.file_removals WHERE bucket_id=p_bucket_id AND name=ANY(p_names)
$$;

-- Orders the other person still counts on: agreed, and not past their date.
CREATE FUNCTION public.deletion_blockers(p_user_id uuid) RETURNS SETOF public.order_requests
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT r.* FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id
 WHERE (r.customer_id=p_user_id OR b.owner_id=p_user_id) AND r.source='app'
  AND r.customer_id IS NOT NULL AND b.owner_id IS NOT NULL
  AND r.status IN ('confirmed','baking','decorating','ready')
  AND (r.snapshot->>'service_date')::date>=(now() AT TIME ZONE coalesce(r.snapshot->>'timezone','UTC'))::date
$$;
CREATE FUNCTION public.deletion_overview() RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object(
  'available',EXISTS(SELECT 1 FROM public.server_jobs WHERE name='remove-files' AND last_run_at>now()-interval '1 day'),
  'pending',(SELECT count(*) FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id
   WHERE (r.customer_id=auth.uid() OR b.owner_id=auth.uid()) AND r.source='app' AND r.status='pending'),
  'blocking',(SELECT coalesce(jsonb_agg(jsonb_build_object('id',o.id,'reference',o.reference,'product_name',o.snapshot->>'product_name',
   'service_date',o.snapshot->>'service_date') ORDER BY o.service_day),'[]') FROM public.deletion_blockers(auth.uid()) o))
$$;

-- Removes orders that nobody is left to read.
CREATE FUNCTION public.erase_orders(p_ids uuid[]) RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE drafts uuid[]:=array(SELECT id FROM public.request_drafts WHERE submitted_order_id=ANY(p_ids));
BEGIN
 INSERT INTO public.file_removals(bucket_id,name)
  SELECT 'conversation-attachments',path FROM public.message_uploads WHERE order_id=ANY(p_ids)
  UNION SELECT 'order-references',path FROM public.request_uploads WHERE draft_id=ANY(drafts) ON CONFLICT DO NOTHING;
 DELETE FROM public.request_attachments WHERE order_id=ANY(p_ids);
 DELETE FROM public.request_events WHERE order_id=ANY(p_ids);
 DELETE FROM public.request_quotes WHERE order_id=ANY(p_ids);
 UPDATE public.order_requests SET source_draft_id=NULL WHERE id=ANY(p_ids);
 DELETE FROM public.request_uploads WHERE draft_id=ANY(drafts);
 DELETE FROM public.request_drafts WHERE id=ANY(drafts);
 DELETE FROM public.capacity_allocations WHERE order_id=ANY(p_ids);
 DELETE FROM public.order_requests WHERE id=ANY(p_ids);
END $$;

CREATE FUNCTION public.delete_account() RETURNS void
LANGUAGE plpgsql SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=auth.uid(); shop uuid; kept uuid[]; closed uuid[]; drafts uuid[];
BEGIN
 IF me IS NULL OR NOT EXISTS(SELECT 1 FROM auth.users WHERE id=me) THEN RAISE EXCEPTION 'Sign in required' USING ERRCODE='42501'; END IF;
 -- The caller's own token says when its password was checked.
 IF NOT EXISTS(SELECT 1 FROM jsonb_array_elements(coalesce(nullif(current_setting('request.jwt.claims',true),'')::jsonb->'amr','[]')) m
  WHERE m->>'method'='password' AND (m->>'timestamp')::numeric>extract(epoch FROM now())-300)
  THEN RAISE EXCEPTION 'Enter the password again' USING ERRCODE='BQ003'; END IF;
 IF NOT EXISTS(SELECT 1 FROM public.server_jobs WHERE name='remove-files' AND last_run_at>now()-interval '1 day')
  THEN RAISE EXCEPTION 'Files cannot be removed now' USING ERRCODE='BQ004'; END IF;
 SELECT id INTO shop FROM public.businesses WHERE owner_id=me FOR UPDATE;
 PERFORM 1 FROM public.order_requests WHERE customer_id=me OR business_id=shop ORDER BY id FOR UPDATE;
 IF EXISTS(SELECT 1 FROM public.deletion_blockers(me)) THEN RAISE EXCEPTION 'Orders are in progress' USING ERRCODE='BQ005'; END IF;

 -- Files in the person's or bakery's own folders, and photos sent in chats.
 INSERT INTO public.file_removals(bucket_id,name)
  SELECT o.bucket_id,o.name FROM storage.objects o WHERE split_part(o.name,'/',1) IN (me::text,shop::text)
   AND o.bucket_id IN ('profile-images','business-images','product-images','order-references')
  UNION SELECT 'conversation-attachments',u.path FROM public.message_uploads u WHERE u.uploader_id=me ON CONFLICT DO NOTHING;

 -- Nobody else reads orders the baker added by hand, or where the other
 -- account is already gone.
 PERFORM public.erase_orders(array(SELECT r.id FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id
  WHERE (r.customer_id=me AND (b.owner_id IS NULL OR b.owner_id=me)) OR (r.business_id=shop AND (r.source='manual' OR r.customer_id IS NULL))));
 DELETE FROM public.businesses b WHERE b.owner_id IS NULL AND NOT EXISTS(SELECT 1 FROM public.order_requests r WHERE r.business_id=b.id);
 kept:=array(SELECT id FROM public.order_requests WHERE customer_id=me OR business_id=shop);

 -- Notifications the others already have may name this person.
 DELETE FROM public.notifications WHERE order_id=ANY(kept);
 -- Close what cannot continue: every open request, and with a bakery also
 -- agreed orders whose date has passed.
 WITH done AS(
  UPDATE public.order_requests SET status=CASE WHEN status<>'pending' THEN 'cancelled' WHEN customer_id=me THEN 'withdrawn' ELSE 'declined' END
   WHERE id=ANY(kept) AND (status='pending' OR (business_id=shop AND status IN ('confirmed','baking','decorating','ready'))) RETURNING id)
  SELECT array_agg(id) INTO closed FROM done;
 INSERT INTO public.order_events(order_id,kind) SELECT unnest(kept),'account_deleted';
 INSERT INTO public.notifications(recipient_id,order_id,kind,body)
  SELECT CASE WHEN r.customer_id=me THEN b.owner_id ELSE r.customer_id END,r.id,'account_deleted',
   CASE WHEN r.customer_id=me THEN 'A customer deleted their account. Their request for ' ELSE 'A bakery deleted its account. Your order for ' END
   ||left(coalesce(r.snapshot->>'product_name','a cake'),100)||' is closed.'
  FROM public.order_requests r JOIN public.businesses b ON b.id=r.business_id WHERE r.id=ANY(closed);

 -- As a customer.
 drafts:=array(SELECT id FROM public.request_drafts WHERE customer_id=me);
 UPDATE public.order_requests SET customer_id=NULL,source_draft_id=NULL,agreement_message_id=NULL,
  agreement_basis=CASE WHEN agreement_basis IS NOT NULL THEN 'Agreed' END,version=version+1,
  snapshot=snapshot||'{"contact_name":"Deleted customer","phone":"","address":"","cake_message":"","instructions":"","attachments":[]}'
  WHERE customer_id=me;
 DELETE FROM public.request_attachments a USING public.request_uploads u WHERE u.path=a.path AND u.draft_id=ANY(drafts);
 DELETE FROM public.request_uploads WHERE draft_id=ANY(drafts);
 DELETE FROM public.request_drafts WHERE id=ANY(drafts);
 UPDATE public.order_reviews SET customer_id=NULL,body='' WHERE customer_id=me;
 UPDATE public.baker_contacts SET linked_customer_id=NULL WHERE linked_customer_id=me;

 -- As a baker.
 IF shop IS NOT NULL THEN
  drafts:=array(SELECT id FROM public.request_drafts WHERE business_id=shop AND submitted_order_id IS NULL);
  INSERT INTO public.file_removals(bucket_id,name) SELECT 'order-references',path FROM public.request_uploads WHERE draft_id=ANY(drafts) ON CONFLICT DO NOTHING;
  DELETE FROM public.request_uploads WHERE draft_id=ANY(drafts);
  DELETE FROM public.request_drafts WHERE id=ANY(drafts);
  UPDATE public.order_requests SET version=version+1,
   snapshot=snapshot||'{"business_name":"Deleted bakery","business_code":"","pickup_address":""}' WHERE business_id=shop;
  UPDATE public.request_drafts SET review=review||'{"business_name":"Deleted bakery","business_code":"","pickup_address":""}'
   WHERE business_id=shop AND review IS NOT NULL;
  UPDATE public.request_quotes SET reason='New price' WHERE actor_id=me AND reason IS NOT NULL;
  DELETE FROM public.order_private_notes WHERE business_id=shop;
  DELETE FROM public.baker_contacts WHERE business_id=shop;
  DELETE FROM public.products WHERE business_id=shop;
  DELETE FROM public.delivery_zones WHERE business_id=shop;
  DELETE FROM public.availability_settings WHERE business_id=shop;
  DELETE FROM public.blocked_dates WHERE business_id=shop;
  DELETE FROM public.capacity_allocations WHERE business_id=shop;
  DELETE FROM public.business_usage_months WHERE business_id=shop;
  DELETE FROM public.saved_businesses WHERE business_id=shop;
  DELETE FROM public.recent_businesses WHERE business_id=shop;
  -- An empty row stays only while a customer's order needs it.
  UPDATE public.businesses SET owner_id=NULL,name='Deleted bakery',description='',owner_name='',contact_phone='',location='',
   pickup_address='',image_path=NULL,cover_path=NULL,onboarding_complete=false,pickup_enabled=false,delivery_enabled=false,
   minimum_paisa=0,code=DEFAULT,revision=revision+1 WHERE id=shop;
  DELETE FROM public.businesses b WHERE b.id=shop AND NOT EXISTS(SELECT 1 FROM public.order_requests r WHERE r.business_id=shop);
 END IF;

 -- What the person wrote or did in orders that stay.
 DELETE FROM public.order_messages WHERE sender_id=me;
 DELETE FROM public.order_message_cursors WHERE user_id=me;
 UPDATE public.order_events SET actor_id=NULL WHERE actor_id=me;
 UPDATE public.order_operations SET actor_id=NULL,operation_input=NULL WHERE actor_id=me;
 UPDATE public.request_quotes SET actor_id=NULL WHERE actor_id=me;
 UPDATE public.order_advances SET recorded_by=NULL WHERE recorded_by=me;
 UPDATE public.order_agreements SET recorded_by=NULL,referenced_message_id=NULL,basis='Agreed' WHERE recorded_by=me;
 UPDATE public.order_cancellation_requests SET requested_by=NULL,reason='Reason removed' WHERE requested_by=me;
 UPDATE public.order_cancellation_requests SET resolved_by=NULL WHERE resolved_by=me;
 UPDATE public.order_reports SET reporter_id=NULL WHERE reporter_id=me;

 -- Supabase's own sign-in records name the person too.
 IF to_regclass('auth.audit_log_entries') IS NOT NULL THEN
  EXECUTE 'DELETE FROM auth.audit_log_entries WHERE payload->>''actor_id''=$1' USING me::text;
  EXECUTE 'DELETE FROM auth.flow_state WHERE user_id=$1' USING me;
 END IF;
 -- Profile, sessions, phones, blocks, saved bakeries and the login go with it.
 DELETE FROM auth.users WHERE id=me;
END $$;

-- The order keeps its time after the bakery's settings are gone.
CREATE OR REPLACE FUNCTION public.order_schedule_view(p_order_id uuid) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path='' AS $$
 SELECT jsonb_build_object('date',r.snapshot->>'service_date','time',to_char(r.due_at AT TIME ZONE z.name,'HH24:MI'),'timezone',z.name)
 FROM public.order_requests r LEFT JOIN public.availability_settings s ON s.business_id=r.business_id
  CROSS JOIN LATERAL(SELECT coalesce(s.timezone,r.snapshot->>'timezone') AS name) z
 WHERE r.id=p_order_id AND public.request_participant(r.id)
$$;

-- The person's own copy of their data.
CREATE OR REPLACE FUNCTION public.account_export_snapshot() RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path='' AS $$
DECLARE me uuid:=auth.uid(); shop uuid;
BEGIN
 IF me IS NULL THEN RAISE EXCEPTION 'Sign in required' USING ERRCODE='42501'; END IF;
 SELECT id INTO shop FROM public.businesses WHERE owner_id=me;
 RETURN jsonb_build_object('format','bakequote-account-export-v2','created_at',now(),
  'email',(SELECT to_jsonb(u)->>'email' FROM auth.users u WHERE u.id=me),
  'profile',(SELECT to_jsonb(p) FROM public.profiles p WHERE p.id=me),
  'bakery',(SELECT to_jsonb(b) FROM public.businesses b WHERE b.id=shop),
  'products',(SELECT coalesce(jsonb_agg(to_jsonb(p) ORDER BY p.created_at),'[]') FROM public.products p WHERE p.business_id=shop),
  'delivery_zones',(SELECT coalesce(jsonb_agg(to_jsonb(z)),'[]') FROM public.delivery_zones z WHERE z.business_id=shop),
  'contacts',(SELECT coalesce(jsonb_agg(jsonb_build_object('name',c.display_name,'phone',c.phone_normalized,'notes',c.notes) ORDER BY c.created_at),'[]')
   FROM public.baker_contacts c WHERE c.business_id=shop),
  'orders',(SELECT coalesce(jsonb_agg(jsonb_build_object('reference',r.reference,'status',r.status,'created_at',r.created_at,'due_at',r.due_at,
    'total_paisa',r.total_paisa,'details',r.snapshot,
    'prices',(SELECT coalesce(jsonb_agg(jsonb_build_object('version',q.version,'estimate',q.estimate,'reason',q.reason,'created_at',q.created_at) ORDER BY q.version),'[]') FROM public.request_quotes q WHERE q.order_id=r.id),
    'received_paisa',(SELECT a.amount_paisa FROM public.order_advances a WHERE a.order_id=r.id),
    'messages',(SELECT coalesce(jsonb_agg(jsonb_build_object('mine',m.sender_id=me,'text',m.body,'photos',cardinality(m.attachment_paths),'sent_at',m.created_at) ORDER BY m.sequence),'[]') FROM public.order_messages m WHERE m.order_id=r.id),
    'review',(SELECT jsonb_build_object('rating',v.rating,'text',v.body,'created_at',v.created_at) FROM public.order_reviews v WHERE v.order_id=r.id),
    'private_notes',(SELECT coalesce(jsonb_agg(n.body ORDER BY n.created_at),'[]') FROM public.order_private_notes n WHERE n.order_id=r.id AND n.business_id=shop)
   ) ORDER BY r.created_at),'[]') FROM public.order_requests r WHERE r.customer_id=me OR r.business_id=shop));
END $$;

REVOKE ALL ON FUNCTION public.claim_file_removals(integer),public.finish_file_removals(text,text[]),public.deletion_blockers(uuid),
 public.deletion_overview(),public.erase_orders(uuid[]),public.delete_account(),public.account_export_snapshot() FROM PUBLIC,anon,authenticated;
GRANT EXECUTE ON FUNCTION public.deletion_overview(),public.delete_account(),public.account_export_snapshot() TO authenticated;
DO $$ BEGIN
 IF EXISTS(SELECT 1 FROM pg_catalog.pg_roles WHERE rolname='service_role') THEN
  GRANT EXECUTE ON FUNCTION public.claim_file_removals(integer),public.finish_file_removals(text,text[]) TO service_role;
 END IF;
END $$;
COMMIT;
