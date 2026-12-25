begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,email,email_confirmed_at) values
 ('10000000-0000-0000-0000-000000000001','one@example.test',now()),
 ('10000000-0000-0000-0000-000000000002','operator@example.test',now());
insert into public.operators(user_id) values('10000000-0000-0000-0000-000000000002');
select ok(not has_table_privilege('authenticated','public.'||t,p),'The app cannot '||p||' '||t)
 from unnest(array['operators','account_suspensions','operator_actions']) t, unnest(array['SELECT','INSERT','UPDATE','DELETE']) p;
select ok(not has_function_privilege('anon','public.'||f,'EXECUTE'),'Signed-out visitors cannot call '||f)
 from unnest(array['is_operator()','list_reports(boolean,bigint,integer)','report_details(uuid)','act_on_report(uuid,text,text)','list_blocked_people()','unblock_person(uuid)','bakery_reviews(text,bigint,integer)']) f;
select ok(not has_function_privilege('authenticated','public.account_suspended(uuid)','EXECUTE'),'Nobody can ask whether someone is suspended');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select is(public.is_operator(),false,'An ordinary account is not an operator');
select throws_ok($$select * from public.list_reports()$$,'42501',null,'An ordinary account cannot list reports');
select throws_ok($$insert into public.operators values('10000000-0000-0000-0000-000000000001')$$,'42501',null,'An account cannot make itself an operator');
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select is(public.is_operator(),true,'An operator is recognised');
select lives_ok($$select * from public.list_reports()$$,'An operator can list reports');
select * from finish();
rollback;
