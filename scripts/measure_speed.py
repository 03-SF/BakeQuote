"""Fills the LOCAL database with a busy year and times every call the app makes.

One bakery gets 10,000 orders and one customer 300, among 60,000 orders of
5,000 people. The times include the local web server but no real network.
Start from an empty database, because the rows stay: npx supabase db reset

  python3 scripts/measure_speed.py            # prints the median and the slow end
"""
import argparse
import datetime as dt
import json
import sys
import time
import uuid
from urllib.parse import urlsplit
import verify_journey as journey
from backend_setup import load_live_config
from verify_access import one, sql
from verify_journey import Actor, open_bakery, sign_up

SEED = """
BEGIN;
SET LOCAL session_replication_role=replica;
CREATE TEMP TABLE people ON COMMIT DROP AS SELECT n,gen_random_uuid() id FROM generate_series(1,5000) n;
INSERT INTO auth.users(id,email,email_confirmed_at) SELECT id,'seed'||n||'@example.test',now() FROM people;
INSERT INTO public.profiles(id,display_name,initial_experience) SELECT id,'Person '||n,CASE WHEN n<=300 THEN 'baker' ELSE 'customer' END FROM people;
INSERT INTO public.baker_profiles(id,identity_complete) SELECT id,true FROM people WHERE n<=300;
INSERT INTO public.customer_profiles(id,identity_complete) SELECT id,true FROM people WHERE n>300;
CREATE TEMP TABLE shops ON COMMIT DROP AS SELECT n,gen_random_uuid() id,id owner FROM people WHERE n<=300;
INSERT INTO public.businesses(id,owner_id,name,onboarding_complete) SELECT id,owner,'Bakery '||n,true FROM shops;
INSERT INTO public.availability_settings(business_id,timezone,lead_days,daily_capacity) SELECT id,'Asia/Karachi',2,50 FROM shops;
CREATE TEMP TABLE o ON COMMIT DROP AS SELECT g n,gen_random_uuid() id,
  CASE WHEN g<=10000 THEN '{shop}'::uuid ELSE s.id END shop, CASE WHEN g<=10000 THEN '{baker}'::uuid ELSE s.owner END baker,
  CASE WHEN g%200=1 THEN '{customer}'::uuid ELSE p.id END customer,
  current_date-300+(g%365) AS day, now()-interval '1 year'+g*interval '8 minutes' AS made
 FROM generate_series(1,60000) g JOIN shops s ON s.n=1+g%300 JOIN people p ON p.n=301+(g*7)%4700;
INSERT INTO public.order_requests(id,reference,submission_token,customer_id,business_id,status,snapshot,created_at,current_quote_version,agreed_quote_version,total_paisa,due_at)
 SELECT id,'BQ-SEED-'||n,gen_random_uuid(),customer,shop,
  CASE WHEN n%20=0 THEN 'cancelled' WHEN n%21=0 THEN 'declined' WHEN day<current_date THEN 'delivered' WHEN n%4=0 THEN 'pending' ELSE 'confirmed' END,
  jsonb_build_object('product_name','Cake '||n%50,'business_name','Bakery','contact_name','Person '||n%4700,'phone','0300'||n,'address','Street '||n,'service_date',day,
   'timezone','Asia/Karachi','instructions',repeat('Blue flowers ',20),'attachments','[]'::jsonb,'estimate',jsonb_build_object('total_paisa',400000,'subtotal_paisa',400000,'delivery_paisa',0,'lines','[]'::jsonb)),
  made,2,2,400000,day+time '15:00' FROM o;
INSERT INTO public.capacity_allocations(business_id,order_id,service_date,status) SELECT r.business_id,r.id,r.service_day::date,r.status FROM public.order_requests r JOIN o USING(id) WHERE r.status IN('confirmed','delivered');
INSERT INTO public.request_quotes(order_id,version,estimate) SELECT id,v,'{{"total_paisa":400000}}' FROM o,generate_series(1,2) v;
INSERT INTO public.request_events(order_id,kind,created_at) SELECT id,'requested',made FROM o;
INSERT INTO public.order_events(order_id,kind,actor_id,created_at) SELECT id,k,baker,made FROM o,unnest(array['quote_revised','quote_agreed','confirmed','status_baking','status_ready']) k;
INSERT INTO public.order_conversations(order_id) SELECT id FROM o;
INSERT INTO public.order_messages(order_id,sender_id,client_message_id,body,created_at)
 SELECT id,CASE WHEN v%2=0 THEN baker ELSE customer END,gen_random_uuid(),'Message number '||v,made+v*interval '1 minute' FROM o,generate_series(1,5) v ORDER BY made,v;
INSERT INTO public.order_message_cursors(order_id,user_id,last_sequence) SELECT order_id,baker,max(sequence)-(o.n%30=0)::int FROM public.order_messages JOIN o ON o.id=order_id GROUP BY 1,2,o.n;
INSERT INTO public.notifications(recipient_id,order_id,kind,body,read_at,created_at) SELECT CASE WHEN v%2=0 THEN baker ELSE customer END,id,'confirmed','Your order is confirmed',CASE WHEN n%10>0 THEN now() END,made FROM o,generate_series(1,4) v ORDER BY made;
INSERT INTO public.order_reviews(order_id,customer_id,rating,body) SELECT r.id,r.customer_id,1+(o.n%5),'Nice cake' FROM public.order_requests r JOIN o USING(id) WHERE r.status='delivered' AND o.n%3=0;
INSERT INTO public.baker_contacts(business_id,phone_normalized,display_name) SELECT '{shop}','0300'||n,'Contact '||n FROM generate_series(1,3000) n;
INSERT INTO public.saved_businesses(user_id,business_id) SELECT p.id,s.id FROM people p JOIN shops s ON s.n=1+p.n%300 WHERE p.n>300;
INSERT INTO public.recent_businesses(user_id,business_id,opened_at) SELECT p.id,s.id,now() FROM people p JOIN shops s ON s.n<=5 WHERE p.n>300;
COMMIT;
ANALYZE;
"""


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--config', default='config/local.json')
    parser.add_argument('--runs', type=int, default=15)
    parser.add_argument('--limit', type=float, default=300, help='Fail when the slow end of a call takes longer (milliseconds)')
    args = parser.parse_args()
    config = load_live_config(args.config)
    if urlsplit(config['SUPABASE_URL']).hostname not in ('127.0.0.1', 'localhost'):
        raise SystemExit('BLOCKED: this runner only works against a local stack.')
    public, stamp = Actor(config['SUPABASE_URL'], config['SUPABASE_PUBLISHABLE_KEY']), uuid.uuid4().hex[:8]
    customer, baker = sign_up(public, 'customer', 'Busy', '', stamp), sign_up(public, 'baker', 'Bella', 'Busy Bakery', stamp)
    open_bakery(baker, 60)
    started = time.time()
    sql(SEED.format(shop=baker.bid, baker=baker.uid, customer=customer.uid))
    print(f'\nFilled in {time.time() - started:.0f} s: ' + ', '.join(f'{n} {t}' for t, n in sql(
        "SELECT relname,reltuples::bigint FROM pg_class WHERE oid IN('public.order_requests'::regclass,'public.order_messages'::regclass,'public.order_events'::regclass,'public.notifications'::regclass,'auth.users'::regclass) ORDER BY 1")))
    order = one(f"SELECT id FROM public.order_requests WHERE business_id='{baker.bid}' AND customer_id='{customer.uid}' AND status='confirmed' ORDER BY created_at DESC LIMIT 1")
    deep = one(f"SELECT id FROM public.order_requests WHERE business_id='{baker.bid}' AND status='delivered' ORDER BY service_day LIMIT 1 OFFSET 3000")
    today = dt.date.today().isoformat()
    shop = dict(business_id=baker.bid)
    row = lambda who, table, query: lambda: who.call('GET', f'/rest/v1/{table}?{query}')
    rpc = lambda who, name, **values: lambda: who.rpc(name, **values)
    done = ['delivered', 'cancelled', 'declined', 'withdrawn']
    live = ['pending', 'confirmed', 'baking', 'decorating', 'ready']
    calls = {
        'Baker: today': rpc(baker, 'baker_today', **shop),
        'Baker: active orders': rpc(baker, 'list_orders', **shop, statuses=live, sort='soonest'),
        'Baker: finished orders': rpc(baker, 'list_orders', **shop, statuses=done, sort='latest'),
        'Baker: finished orders, far down': rpc(baker, 'list_orders', **shop, statuses=done, sort='latest', after=deep),
        'Baker: newest orders': rpc(baker, 'list_orders', **shop, sort='newest'),
        'Baker: search a name': rpc(baker, 'list_orders', **shop, search='person 4001'),
        'Baker: search with no result': rpc(baker, 'list_orders', **shop, search='nobody at all'),
        'Baker: calendar month': rpc(baker, 'baker_order_days', **shop, start=today, days=42),
        'Baker: availability': rpc(baker, 'owner_availability', **shop),
        'Baker: contacts': rpc(baker, 'find_baker_contacts', **shop),
        'Baker: search contacts': rpc(baker, 'find_baker_contacts', **shop, search='contact 2999'),
        'Baker: products': row(baker, 'products', f'business_id=eq.{baker.bid}&order=created_at'),
        'Baker: conversations': rpc(baker, 'list_conversations'),
        'Baker: unread counts': rpc(baker, 'unread_counts'),
        'Baker: notifications': row(baker, 'notifications', 'select=id,order_id,kind,body,created_at,read_at,sequence&kind=neq.message&order=sequence.desc&limit=30'),
        'Baker: changes since': rpc(baker, 'sync_order_changes', after_sequence=0, limit=100),
        'Customer: active orders': rpc(customer, 'list_orders', statuses=live, sort='soonest'),
        'Customer: past orders': rpc(customer, 'list_orders', statuses=done, sort='latest'),
        'Customer: conversations': rpc(customer, 'list_conversations'),
        'Customer: unread counts': rpc(customer, 'unread_counts'),
        'Customer: notifications': row(customer, 'notifications', 'select=id,order_id,kind,body,created_at,read_at,sequence&kind=neq.message&order=sequence.desc&limit=30'),
        'Customer: bakery page': rpc(customer, 'public_business', code=baker.code),
        'Customer: bakery reviews': rpc(customer, 'bakery_reviews', code=baker.code),
        'Customer: bakery menu': rpc(customer, 'public_menu', code=baker.code),
        'Customer: free dates': rpc(customer, 'bakery_availability', code=baker.code, start=today, days=42),
        'Customer: recent bakeries': rpc(customer, 'recent_bakeries'),
        'Order: open': row(customer, 'order_requests', 'id=eq.' + order),
        'Order: prices': row(customer, 'request_quotes', f'order_id=eq.{order}&order=version'),
        'Order: history': row(customer, 'order_events', f'order_id=eq.{order}&order=created_at&limit=50'),
        'Order: messages': row(customer, 'order_messages', f'order_id=eq.{order}&order=sequence.desc&limit=30'),
        'Order: send a message': lambda: journey.send(customer, order, 'Hello'),
        'Account: data file (customer)': rpc(customer, 'account_export_snapshot'),
        'Account: data file (busy bakery)': rpc(baker, 'account_export_snapshot'),
        'Account: what stops deletion': rpc(baker, 'deletion_overview'),
    }
    slow = []
    print(f'\n{"Call":<38}{"median":>9}{"slowest 5%":>12}{"size":>10}')
    for label, call in calls.items():
        times, size = [], 0
        for _ in range(3 if 'data file' in label else args.runs):
            begin = time.perf_counter()
            status, value = call()
            times.append((time.perf_counter() - begin) * 1000)
            size = len(json.dumps(value, default=str))
            if status != 200:
                raise SystemExit(f'{label} failed: {status} {value}')
        times.sort()
        middle, end = times[len(times) // 2], times[min(len(times) - 1, int(len(times) * .95))]
        allowed = 10000 if 'data file' in label else args.limit
        slow += [label] if end > allowed else []
        print(f'{label:<38}{middle:>6.0f} ms{end:>9.0f} ms{size / 1024:>7.0f} kB' + ('  SLOW' if end > allowed else ''))

    # Deleting rolls back here, so the busy accounts can be measured again.
    for who, actor in (('customer', customer), ('busy bakery', baker)):
        taken = [r for r in sql(f"""SET statement_timeout='100s';
BEGIN;
INSERT INTO public.server_jobs VALUES('remove-files',now()) ON CONFLICT(name) DO UPDATE SET last_run_at=now();
UPDATE public.order_requests SET status='delivered' WHERE (customer_id='{actor.uid}' OR business_id IN(SELECT id FROM public.businesses WHERE owner_id='{actor.uid}')) AND status NOT IN('delivered','cancelled','declined');
DO $$ DECLARE t timestamptz:=clock_timestamp(); BEGIN
 PERFORM set_config('request.jwt.claims',jsonb_build_object('sub','{actor.uid}','role','authenticated','amr',jsonb_build_array(jsonb_build_object('method','password','timestamp',extract(epoch FROM now())::bigint)))::text,true);
 PERFORM public.delete_account();
 PERFORM set_config('bq.taken',round(extract(epoch FROM clock_timestamp()-t)*1000)::text,true);
END $$;
SELECT 'taken',current_setting('bq.taken');
ROLLBACK;""") if r[0] == 'taken'][0][1]
        print(f'Account: delete ({who}){"":<{38 - 18 - len(who)}}{int(taken):>6} ms')
    print('\nSlow: ' + ', '.join(slow) if slow else '\nNothing was slow.')
    return 1 if slow else 0


if __name__ == '__main__':
    sys.exit(main())
