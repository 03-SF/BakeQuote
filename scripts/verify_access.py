"""Strangers try everything, on the LOCAL Supabase stack.

A new customer, a new baker and a signed-out visitor call every database
function the API offers, read every table and list every file bucket, always
with the real IDs of other people. Then the whole database is compared with a
copy from before. A new function is included by itself; a new parameter name
has to be added to ARGUMENTS below.

  python3 scripts/verify_journey.py --accounts-file build/accounts.json
  python3 scripts/verify_access.py --accounts-file build/accounts.json
"""
import argparse
import json
import subprocess
import sys
import uuid
from urllib.parse import urlsplit
import verify_journey as journey
from backend_setup import load_live_config
from verify_journey import DATABASE, Actor, check, sign_up

# Meant for everybody: a bakery page that is reached with its code.
PUBLIC = {'public_business', 'public_menu', 'bakery_availability', 'catalog_estimate'}
# Signed-in people may also use these with any open bakery.
SHARED = PUBLIC | {'bakery_reviews', 'request_catalog'}
# These act on the caller's own account, whatever is passed in.
OWN = {'delete_account', 'open_request_draft', 'set_saved_business', 'record_bakery_open'}


def sql(query):
    done = subprocess.run(['docker', 'exec', '-i', DATABASE, 'psql', '-U', 'postgres', '-At', '-F', '\t', '-v', 'ON_ERROR_STOP=1'],
                          input=query, capture_output=True, text=True, timeout=60)
    if done.returncode:
        raise SystemExit('The local database refused a step: ' + done.stderr.strip())
    return [line.split('\t') for line in done.stdout.splitlines()]


def one(query):
    return sql(query)[0][0]


def contents():
    """Every row of every app table and stored file, by table."""
    tables = [t for t, in sql("SELECT tablename FROM pg_tables WHERE schemaname='public'")]
    rows = {t: {r for r, in sql(f"SELECT replace(to_jsonb(t)::text,chr(9),' ') FROM public.{t} t")} for t in tables}
    rows['storage.objects'] = {r for r, in sql("SELECT bucket_id||'/'||name FROM storage.objects")}
    return rows


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument('--config', default='config/local.json')
    parser.add_argument('--accounts-file', required=True, help='Written by verify_journey.py')
    args = parser.parse_args()
    config = load_live_config(args.config)
    if urlsplit(config['SUPABASE_URL']).hostname not in ('127.0.0.1', 'localhost'):
        raise SystemExit('BLOCKED: this runner only works against a local stack.')
    with open(args.accounts_file, encoding='utf-8') as file:
        known = json.load(file)
    sara, ayesha, bakery, order = known['customer']['id'], known['baker']['id'], known['baker']['business'], known['order']
    public, stamp = Actor(config['SUPABASE_URL'], config['SUPABASE_PUBLISHABLE_KEY']), uuid.uuid4().hex[:8]
    print('== Strangers')
    people = {'a new customer': sign_up(public, 'customer', 'Olga', '', stamp), 'a new baker': sign_up(public, 'baker', 'Oscar', "Oscar's Bakery", stamp)}

    draft = one(f"SELECT id FROM public.request_drafts WHERE customer_id='{sara}' ORDER BY submitted_order_id IS NULL DESC LIMIT 1")
    contact = one(f"SELECT id FROM public.baker_contacts WHERE business_id='{bakery}' LIMIT 1")
    product, variant = sql(f"SELECT id,variants->0->>'id' FROM public.products WHERE business_id='{bakery}' LIMIT 1")[0]
    zone = one(f"SELECT id FROM public.delivery_zones WHERE business_id='{bakery}' LIMIT 1")
    version, quote = sql(f"SELECT version,current_quote_version FROM public.order_requests WHERE id='{order}'")[0]
    photo = one(f"SELECT path FROM public.message_uploads WHERE order_id='{order}' LIMIT 1")
    reference = one(f"SELECT a.path FROM public.request_attachments a WHERE a.order_id='{order}' LIMIT 1")
    revision = one(f"SELECT revision FROM public.businesses WHERE id='{bakery}'")
    date = one("SELECT (now()+interval '20 days')::date")
    secrets = [sara, ayesha, known['customer']['email'], known['baker']['email'], order, draft, contact, '5 Main Road', '03007654321', '12 Private Street', 'Private owner', 'Private baker note', 'Is it ready?']

    arguments = {
        'p_order_id': order, 'p_business_id': bakery, 'p_product_id': product, 'p_variant_id': variant, 'p_zone_id': zone, 'p_option_ids': [],
        'p_code': known['baker']['code'], 'p_draft_id': draft, 'p_report_id': known['report'], 'p_user_id': sara, 'p_message_id': None,
        'p_after': None, 'p_before': None, 'p_after_sequence': 0, 'p_limit': 20, 'p_start': date, 'p_date': date, 'p_days': 7, 'p_service_date': date,
        'p_expected_version': int(version), 'p_quote_version': int(quote), 'p_revision': int(revision), 'p_quantity': 1, 'p_sequence': 1, 'p_rating': 1,
        'p_total_paisa': 1000, 'p_amount_paisa': 1, 'p_valid_days': 3, 'p_lead_days': 0, 'p_capacity': 1, 'p_operation_id': str(uuid.uuid4()),
        'p_client_message_id': str(uuid.uuid4()), 'p_review_token': str(uuid.uuid4()), 'p_next_status': 'declined', 'p_local_time': '15:00', 'p_due_at': date + 'T10:00:00Z',
        'p_timezone': 'UTC', 'p_blocked': True, 'p_published': False, 'p_saved': True, 'p_resolved': False, 'p_acknowledge_lead_time': True, 'p_statuses': None, 'p_sort': 'newest',
        'p_name': 'Stranger', 'p_phone': '0300', 'p_notes': 'x', 'p_body': 'Stranger', 'p_basis': 'x', 'p_reason': 'x', 'p_note': 'x', 'p_category': 'spam', 'p_search': None, 'p_extension': 'png',
        'p_experience': 'baker', 'p_business_name': 'x', 'p_platform': 'android', 'p_token': 'strangers-phone-' + stamp, 'p_slot': 'cover', 'p_attachment_paths': [photo],
        'p_snapshot': {'product_name': 'x'}, 'p_estimate': {'subtotal_paisa': 1, 'delivery_paisa': 0, 'total_paisa': 1, 'currency': 'PKR', 'lines': [{'label': 'x', 'amount_paisa': 1}]},
        'p_input': {}, 'p_business': {}, 'p_products': [], 'p_zones': [], 'p_confirmation': 'DELETE',
    }
    special = {('delete_baker_contact', 'p_id'): contact, ('save_baker_contact', 'p_id'): contact, ('request_participant', 'p_id'): order, ('order_participant', 'p_id'): order,
               ('act_on_report', 'p_action'): 'suspend_baker', ('cancellation_command', 'p_action'): 'approve', ('message_object_access', 'p_action'): 'read', ('request_object_access', 'p_action'): 'read',
               ('message_object_access', 'p_path'): photo, ('discard_message_upload', 'p_path'): photo, ('request_object_access', 'p_path'): reference, ('retire_request_upload', 'p_path'): reference,
               ('register_request_upload', 'p_path'): f'{sara}/{draft}/{uuid.uuid4()}.png', ('set_baker_image', 'p_path'): f'{bakery}/cover/{uuid.uuid4()}.png'}
    functions = sql("""SELECT p.proname,coalesce(array_to_string(p.proargnames[1:p.pronargs],','),''),
      has_function_privilege('anon',p.oid,'EXECUTE'),has_function_privilege('authenticated',p.oid,'EXECUTE')
     FROM pg_proc p WHERE p.pronamespace='public'::regnamespace
      AND (has_function_privilege('anon',p.oid,'EXECUTE') OR has_function_privilege('authenticated',p.oid,'EXECUTE')) ORDER BY 1""")

    def values(name, names):
        result = {}
        for n in filter(None, names.split(',')):
            if n == 'p_id':
                result[n] = special.get((name, n), draft)
            elif (name, n) in special:
                result[n] = special[name, n]
            elif n in arguments:
                result[n] = arguments[n]
            else:
                raise SystemExit(f'BLOCKED: add the new parameter {n} of {name} to ARGUMENTS')
        return result

    before = contents()
    print('\n== Every function')
    opened = {name for name, _, visitor, _ in functions if visitor == 't'}
    check(opened == PUBLIC, 'A signed-out visitor is offered only the bakery page', sorted(opened ^ PUBLIC))
    for who, actor in {'a visitor': public, **people}.items():
        calls, told, broken, missed = 0, [], [], []
        for name, names, _, _ in functions:
            if name == 'delete_account':
                continue
            status, value = actor.call('POST', '/rest/v1/rpc/' + name, values(name, names), include_error_code=True)
            calls += 1
            if status == 404 or (status in (400, 300) and value is None):
                missed.append((name, status))
            if status >= 500:
                broken.append((name, status))
            allowed = PUBLIC if actor is public else SHARED
            if status in (200, 204) and name not in allowed and any(s in json.dumps(value, default=str) for s in secrets):
                told.append(name)
            if status in (200, 204) and name in allowed and any(s in json.dumps(value, default=str) for s in secrets):
                told.append(name + ' (public)')
        check(not told, f'{calls} functions tell {who} nothing about other people', told)
        check(not missed, f'Every call by {who} reached its function', missed)
        check(not broken, f'No function crashes for {who}', broken)

    print('\n== Every table')
    for who, actor in {'a visitor': public, **people}.items():
        seen = [t for t in before if t != 'storage.objects' and any(s in json.dumps(actor.call('GET', f'/rest/v1/{t}?limit=1000')[1], default=str) for s in secrets)]
        check(not seen, f'{len(before) - 1} tables show {who} nothing about other people', seen)
        changed = []
        for t in before:
            if t == 'storage.objects':
                continue
            for method, body in (('POST', {}), ('PATCH', {'id': str(uuid.uuid4())}), ('DELETE', None)):
                status, _ = actor.call(method, f'/rest/v1/{t}' + ('' if method == 'POST' else '?limit=1'), body)
                if status in (200, 201, 204):
                    changed.append((t, method, status))
        check(not changed, f'{who.capitalize()} cannot add, change or delete rows directly', changed)

    print('\n== Every file bucket')
    buckets = [b for b, in sql('SELECT id FROM storage.buckets')]
    stored = [(b, n) for b, n in sql('SELECT bucket_id,name FROM storage.objects')]
    for who, actor in {'a visitor': public, **people}.items():
        found = [b for b in buckets for prefix in ('', sara, bakery, order)
                 if actor.call('POST', f'/storage/v1/object/list/{b}', {'prefix': prefix, 'limit': 100})[1] not in ([], None)
                 and isinstance(actor.call('POST', f'/storage/v1/object/list/{b}', {'prefix': prefix, 'limit': 100})[1], list)]
        check(not found, f'{who.capitalize()} can list no bucket', found)
        opened = [n for b, n in stored if actor.call('GET', f'/storage/v1/object/authenticated/{b}/{n}')[0] == 200]
        check(not opened, f'{who.capitalize()} can open none of the {len(stored)} private files', opened)
        for b, n in stored:
            actor.call('DELETE', f'/storage/v1/object/{b}', {'prefixes': [n]})
            actor.call('PUT', f'/storage/v1/object/{b}/{n}', journey.PNG, 'image/png')

    print('\n== Afterwards')
    after = contents()
    mine = [p.uid for p in people.values()] + [r['id'] for r in people['a new baker'].rows('businesses')]
    lost = {t: before[t] - after[t] for t in before}
    lost = {t: [r[:200] for r in rows if not any(m in r for m in mine)] for t, rows in lost.items()}
    check(not any(lost.values()), 'Nothing of anybody else was changed or deleted', {t: r for t, r in lost.items() if r})
    added = {t: [r[:200] for r in after[t] - before[t] if not any(m in r for m in mine)] for t in after}
    check(not any(added.values()), 'Nothing was added in anybody else\'s name', {t: r for t, r in added.items() if r})
    print(f'\n{journey.passed} passed, {len(journey.failures)} failed')
    return 1 if journey.failures else 0


if __name__ == '__main__':
    sys.exit(main())
