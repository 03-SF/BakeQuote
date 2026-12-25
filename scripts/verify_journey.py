"""Full order journey with three real accounts on the LOCAL Supabase stack.

Signs up one customer and two bakers through Auth, verifies them from the local
mail catcher, then drives every order path through the public HTTP API exactly
as the app does. Refuses to run against anything but a local stack.

  npx supabase start
  python3 scripts/verify_journey.py            # prints PASS/FAIL per check
"""
import argparse
import datetime as dt
import html
import json
import os
import re
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor
from urllib.parse import urlsplit
from backend_setup import SetupError, load_live_config
from verify_backend import Api, PNG

MAIL = 'http://127.0.0.1:54324'
SUPABASE = os.environ.get('SUPABASE', 'npx --yes supabase@2.122.0').split()  # as in tests.yml
TIMEZONE = 'Asia/Karachi'
DATABASE = 'supabase_db_bakequote-mobile'  # container name from supabase/config.toml
failures = []
passed = 0


def check(condition, label, detail=None):
    global passed
    if condition:
        passed += 1
        print('PASS:', label)
    else:
        failures.append(label)
        print('FAIL:', label, '' if detail is None else f'-> {detail}')
    return bool(condition)


class Actor(Api):
    def rpc(self, name, /, **params):
        return self.call('POST', '/rest/v1/rpc/' + name,
                         {'p_' + k: v for k, v in params.items()}, include_error_code=True)

    def ok(self, name, /, **params):
        status, value = self.rpc(name, **params)
        if status not in (200, 204):
            raise AssertionError(f'{name} failed: {status} {value}')
        return value

    def rows(self, table, query=''):
        status, value = self.call('GET', f'/rest/v1/{table}?{query}')
        if status != 200:
            raise AssertionError(f'read {table} failed: {status}')
        return value

    def order(self, oid):
        return self.rows('order_requests', 'id=eq.' + oid)[0]


def mail_link(address):
    """Return the verification link from the newest mail to this address."""
    for _ in range(40):
        with urllib.request.urlopen(f'{MAIL}/api/v1/search?query=to:{address}', timeout=5) as r:
            found = json.load(r)['messages']
        if found:
            with urllib.request.urlopen(f'{MAIL}/api/v1/message/{found[0]["ID"]}', timeout=5) as r:
                body = json.load(r)
            link = re.search(r'https?://[^"\s]+/verify\?[^"\s]+', body['HTML'] or body['Text'])
            return html.unescape(link.group(0))
        time.sleep(0.25)
    raise AssertionError('No verification email arrived')


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *_):
        return None


def sign_up(public, role, name, bakery, run):
    email, password = f'{name.lower()}.{run}@example.test', 'Test-' + uuid.uuid4().hex
    status, _ = public.call('POST', '/auth/v1/signup', {
        'email': email, 'password': password, 'data': {'display_name': name}})
    check(status == 200, f'{name} registers')
    status, _ = public.call('POST', '/auth/v1/token?grant_type=password', {'email': email, 'password': password})
    check(status == 400, f'{name} cannot sign in before verifying the email')
    try:
        urllib.request.build_opener(NoRedirect).open(mail_link(email), timeout=10)
    except urllib.error.HTTPError as redirect:
        if redirect.code not in (302, 303):
            raise
    status, login = public.call('POST', '/auth/v1/token?grant_type=password', {'email': email, 'password': password})
    check(status == 200, f'{name} signs in after verifying')
    actor = Actor(public.url, public.key, login['access_token'])
    actor.uid, actor.email, actor.password = login['user']['id'], email, password
    actor.ok('complete_identity', experience=role, name=name, phone='', business_name=bakery)
    return actor


def open_bakery(baker, capacity):
    row = baker.rows('businesses')[0]
    baker.bid, baker.code = row['id'], row['code']
    ids = {k: str(uuid.uuid4()) for k in ('product', 'size', 'flavour', 'finish', 'extra', 'zone')}
    baker.ids = ids
    details = dict(row, description='Custom cakes', owner_name='Private owner', contact_phone='03001234567',
                   location='Lahore', pickup_address='12 Private Street', pickup_enabled=True,
                   delivery_enabled=True, minimum_paisa=0)
    option = lambda key, kind, label, price: {'id': ids[key], 'kind': kind, 'label': label, 'price_paisa': price, 'active': True}
    revision = baker.ok('save_baker_workspace', business_id=baker.bid, revision=row['revision'], business=details, products=[{
        'id': ids['product'], 'name': 'Chocolate cake', 'description': '', 'kind': 'cake', 'active': True, 'minimum_quantity': 1,
        'variants': [{'id': ids['size'], 'label': '2 lb', 'units': 907, 'price_paisa': 300000, 'active': True}],
        'options': [option('flavour', 'flavour', 'Belgian', 0), option('finish', 'finish', 'Buttercream', 50000), option('extra', 'extra', 'Topper', 30000)]}],
        zones=[{'id': ids['zone'], 'name': 'Gulberg', 'fee_paisa': 30000, 'active': True}])
    check(baker.ok('baker_today', business_id=baker.bid)['active'] is False, 'An unfinished bakery is reported as not open')
    baker.ok('activate_business', business_id=baker.bid, revision=revision)
    settings = baker.ok('owner_availability', business_id=baker.bid)
    baker.ok('save_availability', business_id=baker.bid, revision=settings['revision'], timezone=TIMEZONE, lead_days=2, capacity=capacity)
    check(baker.ok('baker_today', business_id=baker.bid)['active'] is True, 'An activated bakery is reported as open')
    baker.today = dt.date.fromisoformat(baker.ok('owner_availability', business_id=baker.bid)['today'])


def day(baker, offset):
    return (baker.today + dt.timedelta(days=offset)).isoformat()


def request_order(customer, baker, date, image=False, **changes):
    draft = customer.ok('open_request_draft', business_id=baker.bid)
    paths = []
    if image:
        path = f"{customer.uid}/{draft['id']}/{uuid.uuid4()}.png"
        customer.ok('register_request_upload', draft_id=draft['id'], path=path)
        status, _ = customer.call('POST', '/storage/v1/object/order-references/' + path, PNG, 'image/png')
        check(status == 200, 'Customer uploads a private reference image')
        paths = [path]
    body = {'product_id': baker.ids['product'], 'variant_id': baker.ids['size'],
            'option_ids': [baker.ids['flavour'], baker.ids['finish'], baker.ids['extra']], 'quantity': 1,
            'service_date': date, 'fulfilment': 'delivery', 'zone_id': baker.ids['zone'], 'address': '5 Main Road',
            'contact_name': 'Sara', 'phone': '03007654321', 'cake_message': 'Happy Birthday',
            'instructions': 'Blue flowers', 'attachments': paths, **changes}
    draft = customer.ok('save_request_draft', id=draft['id'], revision=draft['revision'], input=body)
    draft = customer.ok('review_request', id=draft['id'], revision=draft['revision'])
    oid = customer.ok('submit_request', id=draft['id'], review_token=draft['review_token'])
    check(customer.ok('submit_request', id=draft['id'], review_token=draft['review_token']) == oid,
          'Submitting twice returns the same order')
    return oid


def database(sql, expected):
    """Do what only someone with direct access to the local database can do."""
    done = subprocess.run(['docker', 'exec', DATABASE, 'psql', '-U', 'postgres', '-Atc', sql],
                          capture_output=True, text=True, timeout=20)
    if not done.stdout.startswith(expected):
        raise AssertionError('The local database refused a test step: ' + done.stderr.strip())


def expire_quotes(oid):
    """Time cannot pass inside a test, so move the end of this order's quotes to now in the local database."""
    uuid.UUID(oid)
    database(f"UPDATE public.request_quotes SET expires_at=now() WHERE order_id='{oid}' AND expires_at IS NOT NULL", 'UPDATE')


def quote(baker, oid, total, **options):
    version = baker.order(oid)['current_quote_version']
    return baker.ok('revise_order_quote', order_id=oid, expected_version=version, reason='Custom design', **options, estimate={
        'subtotal_paisa': total, 'delivery_paisa': 0, 'total_paisa': total, 'currency': 'PKR',
        'lines': [{'label': 'Exact quote', 'amount_paisa': total}]})


def agree(customer, oid):
    customer.ok('record_order_agreement', order_id=oid, quote_version=customer.order(oid)['current_quote_version'], basis='I agree')


def confirm_args(baker, oid, at='15:00'):
    row = baker.order(oid)
    return dict(order_id=oid, expected_version=row['version'], quote_version=row['current_quote_version'],
                local_time=at, operation_id=str(uuid.uuid4()))


def confirmed(customer, baker, date, **changes):
    oid = request_order(customer, baker, date, **changes)
    agree(customer, oid)
    baker.ok('confirm_order_local', **confirm_args(baker, oid))
    return oid


def move(actor, oid, status):
    return actor.rpc('transition_order', order_id=oid, expected_version=actor.order(oid)['version'],
                     next_status=status, operation_id=str(uuid.uuid4()))


def cancel(actor, oid, action):
    return actor.rpc('cancellation_command', order_id=oid, expected_version=actor.order(oid)['version'],
                     action=action, operation_id=str(uuid.uuid4()))


def slot(baker, date):
    return baker.ok('bakery_availability', code=baker.code, start=date, days=1)['days'][0]['state']


def main_journey(sara, ayesha, bilal):
    print('\n== Request to Delivered')
    date = day(ayesha, 5)
    oid = request_order(sara, ayesha, date, image=True)
    row = sara.order(oid)
    check(row['status'] == 'pending' and row['snapshot']['estimate']['total_paisa'] == 410000, 'Request is Pending with a server estimate of PKR 4,100')
    check(slot(ayesha, date) == 'available', 'Pending request does not use capacity')
    check(row['snapshot']['pickup_address'] == '', 'Delivery order does not reveal the pickup address')
    check(bilal.rows('order_requests', 'id=eq.' + oid) == [], 'Another baker cannot see the order')
    path = row['snapshot']['attachments'][0]
    get = '/storage/v1/object/authenticated/order-references/' + path
    check(ayesha.call('GET', get)[0] == 200, 'The order\'s baker can open the reference image')
    check(bilal.call('GET', get)[0] != 200, 'Another baker cannot open the reference image')
    agree(sara, oid)
    sent = quote(ayesha, oid, 580000)
    check(sent['valid_until'] == day(ayesha, 3), 'A quote is valid for 3 days unless the baker chooses otherwise', sent['valid_until'])
    check(sara.order(oid)['agreed_quote_version'] is None, 'A revised quote cancels the earlier agreement')
    check(ayesha.rpc('confirm_order_local', **confirm_args(ayesha, oid))[0] != 200, 'Cannot confirm without agreement to the current quote')
    agree(sara, oid)
    args = confirm_args(ayesha, oid)
    check(bilal.rpc('confirm_order_local', **args)[1] == {'code': '42501'}, 'Another baker cannot confirm the order')
    ayesha.ok('confirm_order_local', **args)
    check(ayesha.ok('confirm_order_local', **args)['id'] == oid, 'Repeating a confirmation is safe')
    due = dt.datetime.fromisoformat(sara.order(oid)['due_at'])
    check(due.astimezone(dt.timezone(dt.timedelta(hours=5))).strftime('%Y-%m-%d %H:%M') == date + ' 15:00', 'Due time is stored in bakery time')
    status, _ = ayesha.rpc('record_order_advance', order_id=oid, amount_paisa=500000)
    check(status == 200, 'Advance of PKR 5,000 is accepted on a PKR 5,800 quote', _)
    status, _ = ayesha.rpc('record_order_advance', order_id=oid, amount_paisa=580001)
    check(status != 200, 'Advance above the quoted price is rejected')
    ayesha.ok('record_order_advance', order_id=oid, amount_paisa=200000)
    check([a['amount_paisa'] for a in ayesha.rows('order_advances', 'order_id=eq.' + oid)] == [200000], 'Recording again replaces the total received')
    check(bilal.rpc('record_order_advance', order_id=oid, amount_paisa=1)[1] == {'code': '42501'} and bilal.rows('order_advances') == [],
          'Another baker cannot record or see money received')
    check(sara.rpc('record_order_advance', order_id=oid, amount_paisa=580000)[1] == {'code': '42501'}, 'Customer cannot record money received')
    check([a['amount_paisa'] for a in sara.rows('order_advances')] == [200000], 'Customer sees the money received on their order')
    ayesha.ok('add_order_private_note', order_id=oid, body='Private baker note')
    check(sara.rows('order_private_notes') == [], 'Customer cannot see private notes')
    listed = [o for o in ayesha.ok('baker_today', business_id=ayesha.bid, date=date)['orders'] if o['id'] == oid]
    check(listed and listed[0].get('total_paisa') == 580000, 'Day view shows the agreed price, not the first estimate')
    check(listed and listed[0].get('advance_paisa') == 200000, 'Day view shows the money received')
    check(move(sara, oid, 'baking')[0] != 200, 'Customer cannot move production')
    check(move(ayesha, oid, 'delivered')[0] != 200, 'Production steps cannot be skipped')
    for step in ('baking', 'ready', 'delivered'):
        check(move(ayesha, oid, step)[0] == 200, 'Baker moves the order to ' + step)
    check(sara.rpc('submit_order_review', order_id=oid, rating=5, body='Lovely')[0] == 200, 'Customer reviews the delivered order')
    check(sara.rpc('submit_order_review', order_id=oid, rating=5, body='Lovely')[0] == 200 and sara.rpc('submit_order_review', order_id=oid, rating=1, body='')[0] != 200, 'A repeated review is safe, a second one is rejected')
    return oid


def other_paths(sara, ayesha, bilal):
    print('\n== Withdraw, decline, reschedule, cancel')
    a = request_order(sara, ayesha, day(ayesha, 6))
    check(ayesha.rpc('cancel_manual_order', order_id=a, expected_version=1, operation_id=str(uuid.uuid4()))[0] != 200, 'Baker cannot use the manual cancellation on an app order')
    check(move(sara, a, 'withdrawn')[0] == 200, 'Customer withdraws a Pending request')
    b = request_order(sara, ayesha, day(ayesha, 6))
    check(move(ayesha, b, 'declined')[0] == 200, 'Baker declines a Pending request')
    today = ayesha.ok('baker_today', business_id=ayesha.bid, date=day(ayesha, 6))
    check(today['orders'] == [], 'Day view leaves out withdrawn and declined requests', [o['status'] for o in today['orders']])
    old, new = day(ayesha, 7), day(ayesha, 8)
    c = confirmed(sara, ayesha, old)
    status, _ = ayesha.rpc('reschedule_order_local', order_id=c, expected_version=ayesha.order(c)['version'], service_date=new, local_time='18:30', operation_id=str(uuid.uuid4()))
    row = sara.order(c)
    check(status == 200 and row['snapshot']['service_date'] == new and row['due_at'].startswith(new + 'T13:30'), 'Reschedule moves both date and due time')
    check(cancel(sara, c, 'request')[0] == 200, 'Customer asks to cancel')
    check(move(ayesha, c, 'baking')[0] != 200, 'Production waits while a cancellation is open')
    check(cancel(sara, c, 'approve')[0] != 200, 'Customer cannot approve their own cancellation')
    check(cancel(ayesha, c, 'reject')[0] == 200 and sara.order(c)['status'] == 'confirmed', 'Baker rejects; order stays Confirmed')
    d = confirmed(sara, ayesha, day(ayesha, 9))
    cancel(sara, d, 'request')
    check(cancel(ayesha, d, 'approve')[0] == 200 and sara.order(d)['status'] == 'cancelled', 'Baker approves; order is Cancelled')


def expiry(sara, ayesha):
    print('\n== Quote expiry')
    oid = request_order(sara, ayesha, day(ayesha, 14))
    check(quote(ayesha, oid, 500000, valid_days=7)['valid_until'] == day(ayesha, 7), 'Baker can choose how long a quote is valid')
    check(quote(ayesha, oid, 500000, valid_days=30)['valid_until'] == day(ayesha, 14), 'A quote never lasts beyond the requested date')
    check(ayesha.rpc('revise_order_quote', order_id=oid, expected_version=3, reason='x', valid_days=31, estimate={'total_paisa': 1})[1] == {'code': '22023'},
          'A quote cannot be valid for more than 30 days')
    late = dict(order_id=oid, quote_version=3, basis='I agree')
    expire_quotes(oid)
    check(sara.rpc('record_order_agreement', **late)[1] == {'code': 'BQ001'}, 'Customer cannot agree to an expired quote')
    quote(ayesha, oid, 500000)
    agree(sara, oid)
    expire_quotes(oid)
    args = confirm_args(ayesha, oid)
    check(ayesha.rpc('confirm_order_local', **args)[0] == 200, 'Baker can still confirm after the end date when the customer agreed in time')
    check(ayesha.ok('confirm_order_local', **args)['status'] == 'confirmed' and move(ayesha, oid, 'baking')[0] == 200,
          'A confirmed order continues after its quote ends')


def last_slot(sara, bilal):
    print('\n== Two orders racing for the last slot (capacity 1)')
    for attempt in range(5):
        date = day(bilal, 10 + attempt)
        orders = [request_order(sara, bilal, date) for _ in range(2)]
        for oid in orders:
            agree(sara, oid)
        calls, gate = [confirm_args(bilal, oid) for oid in orders], threading.Barrier(2, timeout=10)

        def go(args):
            gate.wait()
            return bilal.rpc('confirm_order_local', **args)
        with ThreadPoolExecutor(2) as pool:
            results = list(pool.map(go, calls))
        check(sorted(s == 200 for s, _ in results) == [False, True] and slot(bilal, date) == 'full',
              f'Race {attempt + 1}: exactly one order gets the last slot', results if sum(s == 200 for s, _ in results) != 1 else None)


def manual(sara, ayesha, bilal):
    print('\n== Manual orders and contacts')
    row = ayesha.ok('add_manual_order', business_id=ayesha.bid, name='Walk-in', phone='0311', snapshot={'product_name': 'Manual order'},
                    total_paisa=250000, service_date=day(ayesha, 12), operation_id=str(uuid.uuid4()))
    check(row['status'] == 'confirmed' and row['customer_id'] is None, 'Baker adds a manual order without a customer account')
    check(ayesha.rpc('send_order_message', order_id=row['id'], client_message_id=str(uuid.uuid4()), body='hi')[0] != 200, 'Manual orders have no chat')
    drop = dict(order_id=row['id'], expected_version=row['version'], operation_id=str(uuid.uuid4()))
    check(bilal.rpc('cancel_manual_order', **drop)[1] == {'code': '42501'}, 'Another baker cannot cancel it')
    status, error = ayesha.rpc('cancel_manual_order', **drop)
    check(status == 200 and slot(ayesha, day(ayesha, 12)) == 'available', 'Baker can cancel a manual order, which frees the slot', error)
    check(ayesha.rpc('cancel_manual_order', **drop)[0] == 200, 'Repeating that cancellation is safe')
    kept = ayesha.ok('add_manual_order', business_id=ayesha.bid, name='Walk-in', phone='0311', snapshot={'product_name': 'Manual order'},
                     total_paisa=250000, service_date=day(ayesha, 13), operation_id=str(uuid.uuid4()))
    contact = ayesha.ok('save_baker_contact', business_id=ayesha.bid, id=None, phone='0311 1', name='Walk-in', notes='No nuts')
    check(ayesha.rpc('save_baker_contact', business_id=ayesha.bid, id=None, phone='03111', name='Copy')[1] == {'code': '22023'}
          and ayesha.rows('baker_contacts')[0]['notes'] == 'No nuts', 'Saving the same phone again does not wipe the notes')
    spare = ayesha.ok('save_baker_contact', business_id=ayesha.bid, id=None, phone='+92 300 7654321', name='Zara Khan')
    ayesha.ok('save_baker_contact', business_id=ayesha.bid, id=spare['id'], phone='+92 300 7654321', name='Zara Ahmed')
    found = [ayesha.ok('find_baker_contacts', business_id=ayesha.bid, search=s) for s in ('ahmed', '0300-765', 'nuts', '%')]
    check([[c['display_name'] for c in f] for f in found] == [['Zara Ahmed'], ['Zara Ahmed'], ['Walk-in'], []], 'Contacts are found by name, phone or note', found)
    check(bilal.rows('baker_contacts') == [] and sara.rows('baker_contacts') == []
          and bilal.rpc('find_baker_contacts', business_id=ayesha.bid)[1] == {'code': '42501'}
          and bilal.rpc('save_baker_contact', business_id=ayesha.bid, id=contact['id'], phone='999', name='x')[1] == {'code': '42501'}
          and bilal.rpc('save_baker_contact', business_id=bilal.bid, id=contact['id'], phone='999', name='x')[1] == {'code': '22023'}, 'Contacts are private to the bakery')
    bilal.ok('delete_baker_contact', id=spare['id'])
    check(len(ayesha.rows('baker_contacts')) == 2, 'Another baker cannot delete a contact')
    ayesha.ok('delete_baker_contact', id=spare['id'])
    check(len(ayesha.rows('baker_contacts')) == 1, 'Baker deletes a contact')
    return kept['id']


def find_orders(sara, ayesha, bilal):
    print('\n== Finding orders (60 more orders)')
    names = ['Hina Malik', 'Omar Farooq', 'Zainab Noor']

    def add(n):
        return ayesha.ok('add_manual_order', business_id=ayesha.bid, name=names[n % 3], phone=f'0333-55500{n:02}', snapshot={'product_name': f'Tray {n}'},
                         total_paisa=100000 + n, service_date=day(ayesha, 20 + n % 30), operation_id=str(uuid.uuid4()))
    with ThreadPoolExecutor(6) as pool:
        added = list(pool.map(add, range(60)))
    references = {o['reference'] for o in added}
    check(len(references) == 60 and all(re.fullmatch(r'BQ-[2-9A-HJKMNP-Z]{4}-[2-9A-HJKMNP-Z]{4}', r) for r in references), 'New orders get short, distinct numbers', sorted(references)[:2])

    def pages(actor, **options):
        rows, after = [], None
        while True:
            page = actor.ok('list_orders', after=after, **options)
            rows += page
            if len(page) < 20:
                return rows
            after = page[-1]['id']
    bakery = dict(business_id=ayesha.bid)
    everything = {o['id'] for o in ayesha.rows('order_requests', 'select=id')}
    for sort, key, back in (('soonest', lambda o: (o['service_day'], o['created_at'], o['id']), False),
                            ('latest', lambda o: (o['service_day'], o['created_at'], o['id']), True),
                            ('newest', lambda o: (o['created_at'], o['id']), True)):
        rows = pages(ayesha, sort=sort, **bakery)
        check(len(rows) == len(everything) and {o['id'] for o in rows} == everything and rows == sorted(rows, key=key, reverse=back),
              f'Every order appears once, in {sort} order, across {len(rows) // 20 + 1} pages')
    target = added[37]
    def ids(**options):
        return [o['id'] for o in ayesha.ok('list_orders', **bakery, **options)]
    short = target['reference'].replace('-', '').lower()
    check(all(ids(search=s) == [target['id']] for s in ('tray 37', target['reference'], short, '0333-5550037', '+92 333 5550037')), 'One order is found by product, number or phone')
    check(len(pages(ayesha, search='omar', **bakery)) == 20, 'All of one customer\'s orders are found')
    check(set(ids(date=target['service_day'])) == {added[7]['id'], target['id']}, 'Orders are found by date')
    check({o['status'] for o in pages(ayesha, statuses=['cancelled', 'declined'], **bakery)} == {'cancelled', 'declined'}, 'Orders are filtered by status')
    check(ids(search='%') == [] and ids(search='_') == [], 'Search text is matched literally')
    check(bilal.rpc('list_orders', **bakery)[1] == {'code': '42501'} and sara.rpc('list_orders', **bakery)[1] == {'code': '42501'}, 'Only the owner can list a bakery\'s orders')
    mine = pages(sara)
    check(mine and {o['customer_id'] for o in mine} == {sara.uid}, 'A customer lists only their own orders')
    check(sara.rpc('list_orders', after=target['id'])[1] == {'code': '22023'}, 'A customer cannot page from someone else\'s order')
    counted = {d['day']: d for d in ayesha.ok('baker_order_days', business_id=ayesha.bid, start=day(ayesha, 0), days=62)}
    check(counted[target['service_day']] == {'day': target['service_day'], 'booked': 2, 'pending': 0}, 'The calendar counts orders per date', counted.get(target['service_day']))
    check(bilal.rpc('baker_order_days', business_id=ayesha.bid, start=day(ayesha, 0), days=31)[1] == {'code': '42501'}, 'Another baker cannot count them')
    dated = [o for d in counted for o in ayesha.ok('baker_today', business_id=ayesha.bid, date=d)['orders'] if o['due_at']]
    check(any(o['due_time'] == '15:00' for o in dated), 'The day view gives the due time in bakery time')


def send(actor, oid, body='', photos=(), message=None):
    return actor.rpc('send_order_message', order_id=oid, client_message_id=message or str(uuid.uuid4()), body=body, attachment_paths=list(photos))


def photo(actor, oid):
    """Uploads a chat photo exactly as the app does and returns its path."""
    path = actor.ok('new_message_upload', order_id=oid, extension='png')
    status, error = actor.call('POST', '/storage/v1/object/conversation-attachments/' + path, PNG, 'image/png')
    if status not in (200, 201):
        raise AssertionError(f'photo upload failed: {status} {error}')
    return path


def can_open(actor, path):
    direct = actor.call('GET', '/storage/v1/object/authenticated/conversation-attachments/' + path)[0]
    signed = actor.call('POST', '/storage/v1/object/sign/conversation-attachments/' + path, {'expiresIn': 60})[0]
    if (direct == 200) != (signed == 200):
        raise AssertionError(f'download and link disagree: {direct} {signed}')
    return direct == 200


def talk(actor):
    """The caller's conversations by order."""
    return {c['order_id']: c for c in actor.ok('list_conversations')}


def chat(sara, ayesha, bilal, oid):
    print('\n== Chat')
    bucket = '/storage/v1/object/conversation-attachments/'
    details = sara.ok('conversation_details', order_id=oid)
    check(details['other_name'] == "Ayesha's Bakery" and details['can_send'] and oid not in talk(sara), 'A conversation can start from an order without messages')
    first_id = str(uuid.uuid4())
    first = send(sara, oid, 'Is it ready?', message=first_id)[1]
    check(send(sara, oid, 'Is it ready?', message=first_id)[1]['id'] == first['id'], 'Resending a message does not duplicate it')
    check(send(sara, oid, 'Something else', message=first_id)[1] == {'code': '23505'}, 'A message number cannot be reused for other text')
    check(len(ayesha.rows('order_messages', 'order_id=eq.' + oid)) == 1 and bilal.rows('order_messages') == [], 'Only the two participants see the chat')
    send(sara, oid, 'Please add candles')
    waiting = [n['body'] for n in ayesha.rows('notifications', 'kind=eq.message&read_at=is.null&order_id=eq.' + oid)]
    check(waiting == ['New message from Sara'], 'Several messages leave one unread notification', waiting)
    row = talk(ayesha)[oid]
    check((row['other_name'], row['last_body'], row['last_mine'], row['unread']) == ('Sara', 'Please add candles', False, 2)
          and ayesha.ok('unread_counts')['messages'] == 2 and talk(sara)[oid]['unread'] == 0, 'The baker sees one conversation with 2 unread messages', row)
    ayesha.ok('mark_order_messages_read', order_id=oid, sequence=first['sequence'])
    check(talk(ayesha)[oid]['unread'] == 1, 'Reading up to a message leaves later ones unread')
    ayesha.ok('mark_order_messages_read', order_id=oid, sequence=2 ** 53)
    send(sara, oid, 'And a knife')
    check(ayesha.ok('unread_counts')['messages'] == 1, 'A message that arrives after reading is unread')
    other = request_order(sara, ayesha, day(ayesha, 15))
    send(ayesha, other, 'Which flavour?')
    check(list(talk(sara))[:2] == [other, oid] and sara.ok('unread_counts')['messages'] == 1, 'The conversation with the newest message comes first')
    check(bilal.ok('list_conversations') == [] and bilal.ok('unread_counts')['messages'] == 0
          and bilal.rpc('conversation_details', order_id=oid)[1] == {'code': '42501'}
          and bilal.rpc('mark_order_messages_read', order_id=oid, sequence=1)[1] == {'code': '42501'}, 'Another baker sees no conversation, count or details')

    print('\n== Chat photos')
    path = photo(sara, oid)
    check(can_open(sara, path) and not can_open(ayesha, path), 'A photo is private to its sender until the message is sent')
    check(send(ayesha, oid, 'Mine now', [path])[1] == {'code': '22023'}, 'Nobody can send someone else\'s photo')
    check(send(sara, other, 'Wrong order', [path])[1] == {'code': '22023'}, 'A photo cannot be sent in another conversation')
    status, sent = send(sara, oid, '', [path])
    check(status == 200 and talk(ayesha)[oid]['last_photos'] == 1, 'A photo is sent without text', sent)
    check(can_open(sara, path) and can_open(ayesha, path) and not can_open(bilal, path), 'Both participants open the photo, a third account cannot')
    check(sara.call('DELETE', bucket[:-1], {'prefixes': [path]})[1] == [] and can_open(ayesha, path), 'A sent photo cannot be deleted')
    check(send(sara, oid, 'Again', [path])[1] == {'code': '22023'}, 'A photo belongs to one message')
    check(bilal.rpc('new_message_upload', order_id=oid, extension='png')[1] == {'code': '42501'}, 'A third account cannot upload into the conversation')
    guess = f'{oid}/{uuid.uuid4()}.png'
    check(bilal.call('POST', bucket + guess, PNG, 'image/png')[0] != 200 and sara.call('POST', bucket + guess, PNG, 'image/png')[0] != 200, 'Files the server did not name are refused')
    reserved = ayesha.ok('new_message_upload', order_id=oid, extension='png')
    check(sara.call('POST', bucket + reserved, PNG, 'image/png')[0] != 200, 'Nobody can upload to someone else\'s reserved name')
    check(send(ayesha, oid, 'No file', [reserved])[1] == {'code': '22023'}, 'A message needs the uploaded file')
    unsent = photo(sara, oid)
    removed = sara.call('DELETE', bucket[:-1], {'prefixes': [unsent]})[1]
    sara.ok('discard_message_upload', path=unsent)
    check(len(removed) == 1 and not can_open(sara, unsent), 'An unsent photo can be removed')

    print('\n== Report and block')
    check(bilal.rpc('report_order', order_id=oid, category='spam', body='x')[0] != 200, 'A stranger cannot report the order')
    check(sara.rpc('report_order', order_id=oid, category='other', body='Late')[0] == 200, 'A participant can report the order')
    closed = request_order(sara, ayesha, day(ayesha, 15))
    send(sara, closed, 'Before withdrawing')
    move(sara, closed, 'withdrawn')
    check(send(sara, closed, 'After')[1] == {'code': '23514'} and closed in talk(ayesha), 'A closed order keeps its messages but takes no new ones')
    held = photo(ayesha, oid)
    sara.ok('block_order_participant', order_id=oid)
    check([send(a, oid, 'hi')[1] for a in (ayesha, sara)] == [{'code': '42501'}] * 2 and ayesha.rpc('new_message_upload', order_id=oid, extension='png')[1] == {'code': '42501'},
          'After a block neither person can send messages or photos')
    check(send(ayesha, oid, '', [held])[1] == {'code': '42501'} and can_open(ayesha, path) and len(ayesha.rows('order_messages', 'order_id=eq.' + oid)) == 4, 'Earlier messages stay readable')
    seen = {a.uid: a.ok('conversation_details', order_id=oid) for a in (sara, ayesha)}
    check(seen[sara.uid]['blocked_by_me'] and not seen[ayesha.uid]['blocked_by_me'] and not seen[ayesha.uid]['can_send'], 'Only the person who blocked is told so')


def updates(actor, oid):
    """The kinds of order notifications this person got for one order, oldest first."""
    return [n['kind'] for n in actor.rows('notifications', f'kind=neq.message&order=sequence&order_id=eq.{oid}')]


def notifications(sara, ayesha, bilal, oid, by_hand):
    print('\n== Notifications')
    check(updates(ayesha, oid) == ['requested', 'quote_agreed', 'quote_agreed', 'reviewed'], 'The baker is told once about the request, each agreement and the review', updates(ayesha, oid))
    check(updates(sara, oid) == ['quote_revised', 'confirmed', 'status_baking', 'status_ready', 'status_delivered'], 'The customer is told about the price and every step', updates(sara, oid))
    check(updates(bilal, oid) == [] and updates(ayesha, by_hand) == [], 'Other bakers hear nothing, and neither does an order the baker added')
    words = sara.rows('notifications', 'kind=eq.confirmed&order_id=eq.' + oid)[0]['body']
    check(words.startswith("Ayesha's Bakery confirmed your order: Chocolate cake for "), 'The notification says who, what and when', words)
    refused, taken_back = (request_order(sara, bilal, day(bilal, 20)) for _ in range(2))
    move(bilal, refused, 'declined')
    move(sara, taken_back, 'withdrawn')
    check(updates(sara, refused) == ['status_declined'] and updates(bilal, taken_back) == ['requested', 'status_withdrawn'], 'Declining and withdrawing tell the other person')
    moved = confirmed(sara, bilal, day(bilal, 21))
    row = bilal.order(moved)
    bilal.ok('reschedule_order_local', order_id=moved, expected_version=row['version'], service_date=day(bilal, 22), local_time='16:00', operation_id=str(uuid.uuid4()))
    new_day = dt.date.fromisoformat(day(bilal, 22))
    words = sara.rows('notifications', 'kind=eq.rescheduled&order_id=eq.' + moved)[0]['body']
    check(words.endswith(f'to {new_day.day} {new_day:%b %Y}.'), 'A moved order names the new date', words)
    cancel(sara, moved, 'request')
    cancel(bilal, moved, 'reject')
    check(updates(bilal, moved)[-1] == 'cancellation_requested' and updates(sara, moved) == ['confirmed', 'rescheduled', 'cancellation_rejected'], 'Asking to cancel and the answer reach the right person')
    ended = confirmed(sara, bilal, day(bilal, 23))
    cancel(sara, ended, 'request')
    cancel(bilal, ended, 'approve')
    check(updates(sara, ended) == ['confirmed', 'cancelled'], 'An approved cancellation is confirmed to the customer')
    before = sara.ok('unread_counts')['notifications']
    sara.ok('mark_notifications_read', order_id=ended)
    check(before - sara.ok('unread_counts')['notifications'] == 2, 'Opening an order marks only its own updates as read')
    bilal.ok('mark_notifications_read')
    check(bilal.ok('unread_counts')['notifications'] == 0 and sara.ok('unread_counts')['notifications'] == before - 2, 'Marking everything read touches only your own')
    check(sara.call('POST', '/rest/v1/notifications', {'recipient_id': bilal.uid, 'kind': 'x', 'body': 'Fake'})[0] in (401, 403), 'Nobody can send a made-up notification')


def safety(sara, ayesha, bilal, omar, oid):
    print('\n== Reviews and safety')
    shop = sara.ok('public_business', code=ayesha.code)
    shown = sara.ok('bakery_reviews', code=ayesha.code)
    check((shop['review_count'], shop['rating']) == (1, 5) and [set(r) for r in shown] == [{'sequence', 'rating', 'body', 'product_name', 'created_at'}] and shown[0]['body'] == 'Lovely',
          'The bakery page shows the review and the average, without the customer\'s name', shown)
    check(sara.ok('public_business', code=bilal.code)['rating'] is None, 'A bakery without reviews has no rating')
    # Sara blocked Ayesha at the end of the chat section.
    refused = [sara.rpc('open_request_draft', business_id=ayesha.bid)[1]]
    check(refused == [{'code': 'BQ001'}], 'After a block the customer cannot send that baker new requests', refused)
    check([p['name'] for p in sara.ok('list_blocked_people')] == ["Ayesha's Bakery"] and ayesha.ok('list_blocked_people') == [], 'Only the person who blocked sees the block')
    ayesha.ok('unblock_person', user_id=sara.uid)
    check(len(sara.ok('list_blocked_people')) == 1, 'The blocked person cannot lift the block')
    report = ayesha.ok('report_order', order_id=oid, category='harassment', body='Rude words')
    check(report['status'] == 'open' and ayesha.rpc('report_order', order_id=oid, category='spam', body='Again')[1] == {'code': 'BQ002'}, 'Reporting works after a block, once at a time')
    check(bilal.rpc('report_order', order_id=oid, category='spam', body='x')[1] == {'code': '42501'} and len(sara.rows('order_reports')) == 1, 'Others cannot report the order, and the reported person is not told')
    sara.ok('unblock_person', user_id=ayesha.uid)
    check(sara.ok('conversation_details', order_id=oid)['can_send'] and send(sara, oid, 'Sorry')[0] == 200, 'Unblocking lets both write again')

    rid = report['id']
    tries = [bilal.rpc('list_reports')[1], ayesha.rpc('report_details', report_id=rid)[1], sara.rpc('act_on_report', report_id=rid, action='resolve', note='x')[1],
             ayesha.rpc('act_on_report', report_id=rid, action='suspend_customer', note='x')[1]]
    check(tries == [{'code': '42501'}] * 4 and not omar.ok('is_operator'), 'Nobody can use the support tool without being an operator', tries)
    check(omar.call('POST', '/rest/v1/operators', {'user_id': omar.uid})[0] in (401, 403, 404) and omar.call('GET', '/rest/v1/operators')[0] in (401, 403, 404), 'Nobody can make themselves an operator')
    database(f"INSERT INTO public.operators(user_id) VALUES('{uuid.UUID(omar.uid)}')", 'INSERT')
    check([(r['id'] == rid, r['reporter']) for r in omar.ok('list_reports')] == [(True, 'baker'), (False, 'customer')], 'An operator sees both waiting reports, newest first')
    seen = omar.ok('report_details', report_id=rid)
    text = json.dumps(seen)
    check(seen['reporter'] == 'baker' and seen['messages'][-1] == dict(seen['messages'][-1], body='Sorry', **{'from': 'customer'}) and seen['review']['rating'] == 5, 'The report shows the messages and the review', seen)
    check(not any(secret in text for secret in ('5 Main Road', '03007654321', sara.email, 'Private baker note', sara.uid)), 'The report leaves out addresses, phone numbers, emails and private notes')
    check(omar.rows('order_messages') == [] and omar.rows('order_requests') == [], 'Being an operator opens nothing outside reports')
    act = lambda action, note='Checked': omar.rpc('act_on_report', report_id=rid, action=action, note=note)
    check(act('resolve', ' ')[1] == {'code': '22023'}, 'Every action needs a note')
    act('hide_review')
    hidden = sara.ok('public_business', code=ayesha.code)
    act('show_review')
    check((hidden['review_count'], hidden['rating']) == (0, None) and sara.ok('public_business', code=ayesha.code)['review_count'] == 1, 'A hidden review leaves the page and the average, and can come back')
    act('suspend_baker')
    check(sara.ok('public_business', code=ayesha.code) is None and sara.ok('bakery_reviews', code=ayesha.code) == [] and sara.rpc('open_request_draft', business_id=ayesha.bid)[1] == {'code': 'BQ001'}
          and send(ayesha, oid, 'hi')[1] == {'code': '23514'} and ayesha.order(oid)['id'] == oid, 'A suspended bakery is not found and gets no requests, but keeps its orders')
    act('unsuspend_baker')
    act('suspend_customer')
    check(sara.rpc('open_request_draft', business_id=bilal.bid)[1] == {'code': 'BQ001'}, 'A suspended customer cannot send requests to anyone')
    act('unsuspend_customer')
    request_order(sara, ayesha, day(ayesha, 17))
    check(send(ayesha, oid, 'hi')[0] == 200, 'Ending a suspension restores everything')
    act('resolve')
    check(len(omar.ok('list_reports')) == 1 and len(omar.ok('list_reports', resolved=True)) == 1 and updates(ayesha, oid)[-1] == 'report_resolved', 'A closed report leaves the list and the reporter is told')
    done = [a['action'] for a in omar.ok('report_details', report_id=rid)['actions']]
    check(done == ['hide_review', 'show_review', 'suspend_baker', 'unsuspend_baker', 'suspend_customer', 'unsuspend_customer', 'resolve'], 'Everything done is written down', done)
    check(ayesha.rpc('report_order', order_id=oid, category='spam', body='New')[0] == 200, 'After a report is closed the same person can report again')
    return sara.rows('order_reports')[0]['id']


def remove_files(url):
    """Runs the remove-files server function's own code, with the local stack's throwaway server key."""
    status = subprocess.run([*SUPABASE, 'status', '-o', 'env'], capture_output=True, text=True, timeout=120).stdout
    key = re.search(r'^(?:SECRET_KEY|SERVICE_ROLE_KEY)="(.+)"$', status, re.M).group(1)
    code = ("import { removeFiles } from './supabase/functions/remove-files/files.ts';"
            "console.log(JSON.stringify(await removeFiles({ supabaseUrl: process.env.URL_, serviceKey: process.env.KEY_ })));")
    done = subprocess.run(['node', '--input-type=module', '-e', code], capture_output=True, text=True, timeout=60,
                          env={**os.environ, 'URL_': url, 'KEY_': key})
    if done.returncode:
        raise AssertionError('remove-files failed: ' + done.stderr.strip()[-300:])
    return json.loads(done.stdout)


def leftovers(*secrets):
    """Which of these texts are anywhere in the whole database, including Supabase's own tables?"""
    dump = subprocess.run(['docker', 'exec', DATABASE, 'pg_dump', '-U', 'supabase_admin', '--data-only', 'postgres'],
                          capture_output=True, text=True, timeout=60)
    if dump.returncode or 'COPY auth.users' not in dump.stdout:
        raise AssertionError('The local database could not be read: ' + dump.stderr.strip()[-300:])
    return [s for s in secrets if s in dump.stdout]


def deletion(public, sara, ayesha, bilal, stamp):
    print('\n== Deleting an account')
    files = lambda actor, bucket, path: actor.call('GET', f'/storage/v1/object/authenticated/{bucket}/{path}')[0] == 200
    mahnoor = sign_up(public, 'customer', 'Mahnoor', '', stamp)
    kamran = sign_up(public, 'baker', 'Kamran', 'Kamran Ovens', stamp)
    open_bakery(kamran, 3)
    hers = dict(contact_name='Mahnoor Raza', phone='03219998877', address='77 Rose Lane', cake_message='Zoya is 5', instructions='Call Mahnoor')

    # A customer with a finished, an agreed and an open order, a chat, a review, a report and a draft.
    finished = confirmed(mahnoor, ayesha, day(ayesha, 18), image=True, **hers)
    for step in ('baking', 'ready', 'delivered'):
        move(ayesha, finished, step)
    ayesha.ok('record_order_advance', order_id=finished, amount_paisa=100000)
    picture = photo(mahnoor, finished)
    send(mahnoor, finished, 'This is Mahnoor', [picture])
    send(ayesha, finished, 'Your cake is ready')
    mahnoor.ok('submit_order_review', order_id=finished, rating=4, body='From Mahnoor with thanks')
    mahnoor.ok('report_order', order_id=finished, category='other', body='A question')
    reference = mahnoor.order(finished)['snapshot']['attachments'][0]
    avatar = f'{mahnoor.uid}/{uuid.uuid4()}.png'
    check(mahnoor.call('POST', '/storage/v1/object/profile-images/' + avatar, PNG, 'image/png')[0] == 200, 'The customer adds a profile image')
    agreed = confirmed(mahnoor, ayesha, day(ayesha, 19), **hers)
    waiting = request_order(mahnoor, ayesha, day(ayesha, 19), **hers)
    shared = confirmed(mahnoor, kamran, day(kamran, 6), **hers)
    for step in ('baking', 'ready', 'delivered'):
        move(kamran, shared, step)
    mahnoor.ok('open_request_draft', business_id=bilal.bid)

    copy = mahnoor.ok('account_export_snapshot')
    check(copy['email'] == mahnoor.email and len(copy['orders']) == 4 and copy['orders'][0]['messages'][0] == dict(copy['orders'][0]['messages'][0], mine=True, text='This is Mahnoor', photos=1)
          and copy['orders'][0]['review']['rating'] == 4 and copy['orders'][0]['received_paisa'] == 100000, 'The data file has the profile, orders, messages, reviews and payments')
    check(not any(secret in json.dumps(copy) for secret in (sara.email, sara.uid, ayesha.uid, ayesha.email, 'Private baker note')), 'It holds nobody else\'s account details')

    if not mahnoor.ok('deletion_overview')['available']:
        check(mahnoor.rpc('delete_account')[1] == {'code': 'BQ004'}, 'Nothing can be deleted before the server can remove files')
    remove_files(public.url)
    seen = mahnoor.ok('deletion_overview')
    check(seen['available'] and seen['pending'] == 1 and [o['id'] for o in seen['blocking']] == [agreed], 'The app is told which agreed order is in the way', seen)
    check(mahnoor.rpc('delete_account')[1] == {'code': 'BQ005'} and len(mahnoor.rows('order_requests')) == 4, 'An agreed order stops the deletion and nothing changes')
    cancel(mahnoor, agreed, 'request')
    cancel(ayesha, agreed, 'approve')
    before, price = ayesha.order(finished), ayesha.ok('public_business', code=ayesha.code)
    check(public.rpc('delete_account')[0] in (401, 403, 404) and sara.rpc('erase_orders', ids=[finished])[0] in (403, 404) and sara.rpc('claim_file_removals')[0] in (403, 404), 'Visitors and other accounts cannot delete anything')
    check(files(ayesha, 'order-references', reference) and can_open(ayesha, picture), 'The baker can open the photos until then')
    mahnoor.ok('delete_account')

    login = lambda who: public.call('POST', '/auth/v1/token?grant_type=password', {'email': who.email, 'password': who.password})[0]
    check(login(mahnoor) == 400, 'The deleted person cannot sign in')
    check(all(mahnoor.rows(t) == [] for t in ('profiles', 'order_requests', 'order_messages', 'notifications', 'order_reviews')) and mahnoor.rpc('delete_account')[1] == {'code': '42501'}, 'A phone that is still signed in sees nothing')
    after = ayesha.order(finished)
    gone = {'contact_name': 'Deleted customer', 'phone': '', 'address': '', 'cake_message': '', 'instructions': '', 'attachments': []}
    check(after['customer_id'] is None and after['snapshot'] == {**before['snapshot'], **gone} and [after[k] for k in ('status', 'total_paisa', 'due_at', 'reference')] == [before[k] for k in ('status', 'total_paisa', 'due_at', 'reference')],
          'The baker still opens the finished order, with the cake, date and price but no personal details', after)
    check(ayesha.rows('order_advances', 'order_id=eq.' + finished)[0]['amount_paisa'] == 100000 and len(ayesha.rows('request_quotes', 'order_id=eq.' + finished)) == 1, 'The baker keeps the prices and the money received')
    check(finished in [o['id'] for o in ayesha.ok('list_orders', business_id=ayesha.bid, search='Deleted customer')], 'The baker still finds it in the list')
    check(ayesha.order(waiting)['status'] == 'withdrawn' and updates(ayesha, waiting) == ['account_deleted'] and updates(ayesha, finished) == [], 'The open request is closed and the baker is told')
    chat_now = ayesha.ok('conversation_details', order_id=finished)
    check((chat_now['other_name'], chat_now['can_send']) == ('Deleted customer', False) and [m['body'] for m in ayesha.rows('order_messages', 'order_id=eq.' + finished)] == ['Your cake is ready'], 'Their messages are gone, the baker\'s own stay, and nobody can write')
    now = ayesha.ok('public_business', code=ayesha.code)
    check((now['review_count'], now['rating']) == (price['review_count'], price['rating']) and ayesha.ok('bakery_reviews', code=ayesha.code)[0]['body'] == '', 'The stars still count, without the words')
    check(not can_open(ayesha, picture) and not files(ayesha, 'order-references', reference), 'The photos cannot be opened any more')
    done = remove_files(public.url)
    check(done == {'removed': 3, 'failed': 0} and remove_files(public.url)['removed'] == 0, 'The photo files are removed from storage, once', done)
    left = leftovers(mahnoor.uid, mahnoor.email, 'Mahnoor', '03219998877', '77 Rose Lane', 'Zoya')
    check(left == [], 'A search of the whole database finds none of their details', left)
    check(leftovers(sara.email) == [sara.email], 'The same search does find someone who is still here')

    # A baker with their own and others' orders. The other account of one order is already gone.
    theirs = confirmed(sara, kamran, day(kamran, 7))
    open_request = request_order(sara, kamran, day(kamran, 8))
    quote(kamran, open_request, 500000)
    send(kamran, theirs, 'Kamran here')
    sara.ok('open_request_draft', business_id=kamran.bid)
    sara.call('POST', '/rest/v1/saved_businesses', {'user_id': sara.uid, 'business_id': kamran.bid})
    kamran.ok('add_order_private_note', order_id=theirs, body='Kamran private note')
    kamran.ok('add_manual_order', business_id=kamran.bid, name='Kamran cousin', phone='0312', snapshot={'product_name': 'Tray'}, total_paisa=1000, service_date=day(kamran, 9), operation_id=str(uuid.uuid4()))
    kamran.ok('save_baker_contact', business_id=kamran.bid, id=None, phone='0312', name='Kamran cousin')
    cover = f'{kamran.bid}/cover/{uuid.uuid4()}.png'
    check(kamran.call('POST', '/storage/v1/object/business-images/' + cover, PNG, 'image/png')[0] == 200, 'The baker adds a cover image')
    seen = kamran.ok('deletion_overview')
    check([o['id'] for o in seen['blocking']] == [theirs] and kamran.rpc('delete_account')[1] == {'code': 'BQ005'}, 'A customer\'s agreed order stops a baker too; an order added by hand does not', seen)
    cancel(sara, theirs, 'request')
    cancel(kamran, theirs, 'approve')
    kamran.ok('delete_account')
    kept = sara.order(open_request)
    check(kept['status'] == 'declined' and kept['snapshot']['business_name'] == 'Deleted bakery' and kept['total_paisa'] == 500000 and kept['snapshot']['contact_name'] == 'Sara'
          and sara.order(theirs)['snapshot']['product_name'] == 'Chocolate cake', 'The customer still opens their orders, from "Deleted bakery"', kept)
    times = sara.ok('order_schedule_view', order_id=theirs)
    check((times['time'], times['timezone']) == ('15:00', TIMEZONE) and [q['reason'] for q in sara.rows('request_quotes', 'order=version&order_id=eq.' + open_request)] == [None, 'New price'], 'The date, time and price history still load, without the baker\'s words', times)
    check(updates(sara, open_request) == ['account_deleted'] and sara.ok('conversation_details', order_id=theirs)['other_name'] == 'Deleted bakery', 'The customer is told about the request that was open')
    check(sara.ok('public_business', code=kamran.code) is None and sara.rpc('open_request_draft', business_id=kamran.bid)[0] != 200 and sara.rows('saved_businesses', 'business_id=eq.' + kamran.bid) == [], 'The bakery page is gone and takes no requests')
    check(remove_files(public.url) == {'removed': 1, 'failed': 0} and public.call('GET', '/storage/v1/object/public/business-images/' + cover)[0] != 200, 'The bakery\'s images are removed')
    left = leftovers(kamran.uid, kamran.email, kamran.code, 'Kamran', '12 Private Street, K', shared)
    check(left == [], 'A search of the whole database finds none of the baker\'s details, nor the order both people left', left)
    check(login(kamran) == 400 and login(sara) == 200 and len(sara.rows('profiles')) == 1, 'Other accounts are untouched')
    again = sign_up(public, 'customer', 'Mahnoor', '', stamp)
    check(again.uid != mahnoor.uid and again.rows('order_requests') == [], 'The same email can register again and starts empty')
    return again


def run(config, accounts_file):
    if urlsplit(config['SUPABASE_URL']).hostname not in ('127.0.0.1', 'localhost'):
        raise SetupError('This runner creates accounts and orders, so it only runs against a local stack.')
    public, stamp = Actor(config['SUPABASE_URL'], config['SUPABASE_PUBLISHABLE_KEY']), uuid.uuid4().hex[:8]
    print('== Accounts')
    sara = sign_up(public, 'customer', 'Sara', '', stamp)
    ayesha = sign_up(public, 'baker', 'Ayesha', "Ayesha's Bakery", stamp)
    bilal = sign_up(public, 'baker', 'Bilal', "Bilal's Bakery", stamp)
    check(public.call('GET', '/rest/v1/order_requests')[0] in (401, 403), 'Signed-out visitors cannot read orders')
    open_bakery(ayesha, 5)
    open_bakery(bilal, 1)
    shown = public.ok('public_business', code=ayesha.code)
    check(shown['name'] == "Ayesha's Bakery" and not {'owner_id', 'owner_name', 'contact_phone', 'pickup_address'} & set(shown), 'Public bakery page hides private details')
    oid = main_journey(sara, ayesha, bilal)
    other_paths(sara, ayesha, bilal)
    expiry(sara, ayesha)
    last_slot(sara, bilal)
    kept = manual(sara, ayesha, bilal)
    find_orders(sara, ayesha, bilal)
    chat(sara, ayesha, bilal, oid)
    notifications(sara, ayesha, bilal, oid, kept)
    omar = sign_up(public, 'customer', 'Omar', '', stamp)
    report = safety(sara, ayesha, bilal, omar, oid)
    leaving = deletion(public, sara, ayesha, bilal, stamp)
    open_chat = request_order(sara, bilal, day(bilal, 16))
    if accounts_file:
        with open(accounts_file, 'w', encoding='utf-8') as out:
            json.dump({'order': oid, 'chat': open_chat, 'manual': kept, 'report': report, **{n: {'email': a.email, 'password': a.password, 'id': a.uid, 'business': getattr(a, 'bid', None), 'code': getattr(a, 'code', None)}
                       for n, a in (('customer', sara), ('baker', ayesha), ('other', bilal), ('operator', omar), ('leaving', leaving))}}, out)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--config', default='config/local.json')
    parser.add_argument('--accounts-file', help='Write the throwaway local accounts here for the app-level tests')
    args = parser.parse_args()
    try:
        run(load_live_config(args.config), args.accounts_file)
    except SetupError as error:
        print('BLOCKED:', error)
        return 2
    except AssertionError as error:
        failures.append(str(error))
        print('STOPPED:', error)
    print(f'\n{passed} passed, {len(failures)} failed')
    for label in failures:
        print('  -', label)
    return 1 if failures else 0


if __name__ == '__main__':
    sys.exit(main())
