-- Fails when a later migration forgets to close something. Supabase gives every
-- new table and function to visitors and signed-in people until it is revoked.
begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();

select bag_eq($$select p.proname::text from pg_proc p where p.pronamespace='public'::regnamespace
  and has_function_privilege('anon',p.oid,'EXECUTE')
  and not exists(select 1 from pg_depend d where d.objid=p.oid and d.deptype='e')$$,
 array['bakery_availability','catalog_estimate','public_business','public_menu'],
 'Signed-out visitors can call only what the shared bakery page needs');
select is_empty($$select c.relname::text from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in('r','p') and not c.relrowsecurity$$,
 'Every table has row security');
select is_empty($$select c.relname::text from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in('v','m')$$,
 'There are no views, which would skip row security');
select is_empty($$select c.relname::text from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in('r','p')
  and (has_table_privilege('anon',c.oid,'SELECT,INSERT,UPDATE,DELETE,TRUNCATE') or has_any_column_privilege('anon',c.oid,'SELECT,INSERT,UPDATE'))$$,
 'Signed-out visitors have no table');
select is_empty($$select c.relname::text from pg_class c where c.relnamespace='public'::regnamespace and c.relkind in('r','p')
  and (has_table_privilege('authenticated',c.oid,'INSERT,UPDATE,DELETE,TRUNCATE') or has_any_column_privilege('authenticated',c.oid,'INSERT'))$$,
 'Signed-in people never write to a table directly');
select bag_eq($$select c.relname||'.'||a.attname from pg_class c join pg_attribute a on a.attrelid=c.oid and a.attnum>0 and not a.attisdropped
  where c.relnamespace='public'::regnamespace and c.relkind in('r','p') and has_column_privilege('authenticated',c.oid,a.attnum,'UPDATE')$$,
 array['businesses.image_path','businesses.name','profiles.display_name','profiles.image_path','profiles.locale','profiles.phone'],
 'except for these columns of their own profile and bakery');
select is_empty($$select p.proname::text from pg_proc p where p.pronamespace='public'::regnamespace and p.prosecdef
  and not coalesce(p.proconfig,'{}') && array['search_path=','search_path=""']$$,
 'Every privileged function has a fixed empty search path');
select bag_eq($$select id::text from storage.buckets where public$$,array['business-images','product-images'],
 'Only bakery and product pictures are public files');
select is_empty($$select id::text from storage.buckets where file_size_limit is null or allowed_mime_types is null$$,
 'Every bucket limits the size and type of files');
select bag_eq($$select tablename::text from pg_publication_tables where pubname='supabase_realtime'$$,array['notifications','order_messages'],
 'Only messages and notifications are sent live');

select * from finish();
rollback;
