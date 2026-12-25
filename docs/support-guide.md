# Support guide: handling reports

People report an order from its messages. Reports appear in the app under **Account → Reports (support)**, for support operators only.

## Make someone an operator

There is no button for this, on purpose. In the Supabase project, open the SQL editor and run this with the operator's sign-in email:

```sql
insert into public.operators(user_id)
select id from auth.users where email = 'OPERATOR_EMAIL';
```

To remove an operator:

```sql
delete from public.operators
where user_id = (select id from auth.users where email = 'OPERATOR_EMAIL');
```

Use an account with a strong password that is used for nothing else: an operator can read the messages of every reported order.

## What an operator sees and can do

- The report, the order number, product and status, both names, the review, and the last 100 messages. Photos, addresses, phone numbers, emails and the baker's private notes are not shown.
- **Hide review**: takes it off the bakery page and out of the average.
- **Suspend** a customer or baker: they cannot send messages or have new requests, and a suspended bakery cannot be found. Current orders continue. The person is told.
- **Close report**: the person who reported is told that it was looked at, not what was decided.

Every action needs a note and can be undone. The database keeps who opened a report, and who did what and when (`operator_actions`).
