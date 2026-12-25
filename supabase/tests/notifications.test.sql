begin;
create extension if not exists pgtap with schema extensions;
set local search_path=public,extensions;
select no_plan();
insert into auth.users(id,email,email_confirmed_at) values
 ('10000000-0000-0000-0000-000000000001','one@example.test',now()),
 ('10000000-0000-0000-0000-000000000002','two@example.test',now());
select ok(not has_table_privilege('authenticated','public.push_devices','SELECT') and not has_table_privilege('authenticated','public.push_outbox','SELECT'),'Phone addresses are not readable from the app');
select ok(not has_function_privilege('authenticated','public.claim_push_batch(integer)','EXECUTE') and not has_function_privilege('authenticated','public.finish_push(uuid,boolean,text[])','EXECUTE')
 and not has_function_privilege('anon','public.claim_push_batch(integer)','EXECUTE'),'Only the server can take waiting pushes');
select ok(has_function_privilege('service_role','public.claim_push_batch(integer)','EXECUTE'),'The server function can take waiting pushes');
select ok(not has_function_privilege('anon','public.register_push_device(text,text)','EXECUTE'),'Signed-out phones cannot register');

insert into public.notifications(recipient_id,kind,body) values('10000000-0000-0000-0000-000000000001','confirmed','No phone yet');
select is((select count(*)::int from public.push_outbox),0,'Nothing is queued without a phone');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000001","role":"authenticated"}',true);
select lives_ok($$select public.register_push_device('shared-phone-address-01','android')$$,'A phone registers');
select throws_ok($$insert into public.notifications(recipient_id,kind,body) values('10000000-0000-0000-0000-000000000002','x','Forged')$$,'42501',null,'The app cannot write notifications');
reset role;
insert into public.notifications(id,recipient_id,kind,body) values
 ('20000000-0000-0000-0000-000000000001','10000000-0000-0000-0000-000000000001','confirmed','First'),
 ('20000000-0000-0000-0000-000000000002','10000000-0000-0000-0000-000000000001','message','Second'),
 ('20000000-0000-0000-0000-000000000003','10000000-0000-0000-0000-000000000002','confirmed','Other person');
select results_eq($$select notification_id::text,title,tokens from public.claim_push_batch() order by 1$$,
 $$values('20000000-0000-0000-0000-000000000001','Order update',array['shared-phone-address-01']),('20000000-0000-0000-0000-000000000002','New message',array['shared-phone-address-01'])$$,
 'Only people with a phone are queued');
select is((select count(*)::int from public.claim_push_batch()),0,'A taken push is not given out twice');
select public.finish_push('20000000-0000-0000-0000-000000000001',true);
select public.finish_push('20000000-0000-0000-0000-000000000002',false);
update public.push_outbox set next_attempt_at=now();
select is((select array_agg(body) from public.claim_push_batch()),array['Second'],'Only the failed push is offered again');
update public.push_outbox set next_attempt_at=now(),attempts=5;
select is((select count(*)::int from public.claim_push_batch()),0,'A push is given up after five attempts');
set local role authenticated;
select set_config('request.jwt.claims','{"sub":"10000000-0000-0000-0000-000000000002","role":"authenticated"}',true);
select lives_ok($$select public.register_push_device('shared-phone-address-01','android')$$,'The next person signs in on the same phone');
select is((select count(*)::int from public.notifications),1,'Notifications are private');
reset role;
insert into public.notifications(recipient_id,kind,body) values
 ('10000000-0000-0000-0000-000000000001','confirmed','For the person who left'),('10000000-0000-0000-0000-000000000002','confirmed','For the new person');
select is((select array_agg(body) from public.claim_push_batch()),array['For the new person'],'The phone only gets pushes for whoever uses it now');
insert into public.notifications(recipient_id,kind,body) values('10000000-0000-0000-0000-000000000002','confirmed','Seen');
update public.notifications set read_at=now() where body='Seen';
select is((select count(*)::int from public.claim_push_batch()),0,'What was already read is not pushed');
select public.finish_push(null,true,array['shared-phone-address-01']);
select is((select count(*)::int from public.push_devices),0,'A dead phone is removed');
select * from finish();
rollback;
