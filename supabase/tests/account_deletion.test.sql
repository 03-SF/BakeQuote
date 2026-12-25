begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,email,email_confirmed_at) values
 ('10000000-0000-0000-0000-000000000001','one@example.test',now());
create function pg_temp.sign_in(method text,seconds_ago integer) returns void language sql as $$
 select set_config('request.jwt.claims',jsonb_build_object('sub','10000000-0000-0000-0000-000000000001','role','authenticated',
  'amr',jsonb_build_array(jsonb_build_object('method',method,'timestamp',extract(epoch from now())::bigint-seconds_ago)))::text,true) $$;

select ok(not has_table_privilege('authenticated','public.'||t,p),'The app cannot '||p||' '||t)
 from unnest(array['file_removals','server_jobs']) t, unnest(array['SELECT','INSERT','UPDATE','DELETE']) p;
select ok(not has_function_privilege(r,'public.'||f,'EXECUTE'),r||' cannot call '||f)
 from unnest(array['anon','authenticated']) r,
  unnest(array['claim_file_removals(integer)','finish_file_removals(text,text[])','deletion_blockers(uuid)','erase_orders(uuid[])']) f;
select ok(not has_function_privilege('anon','public.'||f,'EXECUTE'),'Signed-out visitors cannot call '||f)
 from unnest(array['delete_account()','deletion_overview()','account_export_snapshot()']) f;
select ok(has_function_privilege('service_role','public.claim_file_removals(integer)','EXECUTE'),'The server function can collect files');

delete from public.server_jobs;
set local role authenticated;
select pg_temp.sign_in('password',301);
select throws_ok('select public.delete_account()','BQ003',null,'A password entered more than five minutes ago is not enough');
select pg_temp.sign_in('otp',10);
select throws_ok('select public.delete_account()','BQ003',null,'Signing in with an email link is not enough');
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select throws_ok('select public.delete_account()','BQ003',null,'A session that does not say how it signed in is not enough');
select pg_temp.sign_in('password',10);
select throws_ok('select public.delete_account()','BQ004',null,'Nothing is deleted while files cannot be removed');
select is((public.deletion_overview()->>'available')::boolean,false,'and the app is told so');
reset role;
insert into public.server_jobs values('remove-files',now()-interval '25 hours');
set local role authenticated;
select throws_ok('select public.delete_account()','BQ004',null,'A server function that stopped coming also stops deletion');
reset role;
select is((select count(*) from auth.users where id='10000000-0000-0000-0000-000000000001'),1::bigint,'The refused account is still there');

insert into public.file_removals(bucket_id,name) values('profile-images','a'),('profile-images','b');
set local role service_role;
select is((select count(*) from public.claim_file_removals() where name in ('a','b')),2::bigint,'Waiting files are handed out');
select is((select count(*) from public.claim_file_removals() where name in ('a','b')),0::bigint,'but not twice at once');
select public.finish_file_removals('profile-images',array['a']);
reset role;
select results_eq($$select name from public.file_removals where name in ('a','b')$$,$$values ('b')$$,'A removed file leaves the queue, a failed one stays');

set local role authenticated;
select lives_ok('select public.delete_account()','A fresh password and a working server delete the account');
reset role;
select is((select count(*) from auth.users where id='10000000-0000-0000-0000-000000000001')
 +(select count(*) from public.profiles where id='10000000-0000-0000-0000-000000000001'),0::bigint,'The login and the profile are gone');
select * from finish();
rollback;
