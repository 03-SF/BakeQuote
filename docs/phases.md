# BakeQuote: implementation phases

Status: **approved by the owner** (2026-12-25). On 2026-12-26 the owner approved Phases 3-7 in one run, without a stop between them. Phases 1-7 are finished on the local test backend, except real push delivery, which needs the owner's accounts ([server-functions.md](server-functions.md)). On the same day the owner started Phase 8; what is left of it needs the owner. Results are in [project-status.md](project-status.md). Requirement IDs refer to [requirements.md](requirements.md).

These phases cover only the work that is left. They assume the existing Flutter app and Supabase database are reused (decision D1). They replace the old project's Phase 1-10 numbering.

## Rules for every phase

- A phase starts only after the owner approves the one before it.
- A phase is done when its "Done when" line is true with real accounts, not only simulated tests.
- Existing tests must still pass, and new behaviour gets its own tests.

## Phase 1: Move and prove the existing app

The old project was never tested with real customer and baker accounts, so this comes before anything new.

- Move the Flutter app, database migrations, tests and useful docs into this repository. Leave the web demo behind.
- Run the Flutter and database tests, and set them to run on every push.
- Set up a test backend with one customer and two bakers.
- Take one order from sign-up to Delivered, plus withdraw, decline, reschedule and cancel.
- Check that the bakers cannot see each other's data, and that two orders cannot take the last slot.
- Fix the faults this finds.

**Covers:** proof of the written parts of M1-M7. **Depends on:** nothing.
**Done when:** the full order journey works between three real test accounts.

## Phase 2: Prices, quotes and payments

- Enter quotes, manual order prices and advances in rupees instead of paisa (ORD-8).
- Add an expiry date to quotes, and block agreement to or confirmation of an expired one (ORD-9).
- Show advances received and the remaining balance (OPS-4).

**Depends on:** Phase 1; decision D6.
**Done when:** a baker can quote PKR 5,800 by typing 5800, record an advance, and see the correct balance.

## Phase 3: Baker workspace

- Sort orders sensibly. Today they are ordered by a random ID, so a new request can land on a later page.
- Search and filter orders by status, date and customer (OPS-5).
- Show orders on the baker's calendar (AVL-4).
- List, search and edit saved contacts, and use one in a manual order (OPS-6).

**Depends on:** Phase 1.
**Done when:** a baker with 50 or more orders can quickly find any order and see what is due on any date.

## Phase 4: Messages

- Build the Messages tab with a conversation list and unread counts (MSG-2).
- Show new messages without a manual refresh (MSG-3).
- Allow images in chat, visible only to the two people in the order (MSG-4).

**Depends on:** Phase 1.
**Done when:** two accounts can chat live with text and photos, and a third account cannot open either.

## Phase 5: Notifications

- Create notifications for new requests, quotes, agreements, status changes, reschedules and cancellations. Today only chat messages create one.
- Add a notifications screen with read and unread states (MSG-5).
- Add push notifications for Android and iOS (MSG-6).

**Depends on:** Phase 4; a Firebase project, and an Apple developer account for iOS push.
**Done when:** each side learns about every important order change without opening that order.

## Phase 6: Reviews and safety

- Show reviews and the average rating on bakery pages (DSC-4).
- Let a person choose a reason and write details when reporting. Today the app sends fixed text.
- List blocked people and allow unblocking.
- Build a restricted tool to read and resolve reports (SAF-3).

**Depends on:** Phase 1; decision D8.
**Done when:** a review appears on the bakery page, and a report can be opened and resolved.

## Phase 7: Account deletion and data export

- Delete an account from inside the app after confirming the password (ACC-5).
- Remove personal data and images, and keep what the other party needs in their order history.
- Save the data export as a file (ACC-6). Optional.

**Depends on:** Phases 4-6, so deletion covers everything they store; decision D7.
**Done when:** a deleted account cannot log in, its personal data is gone, and the other person's orders still open.

## Phase 8: Release preparation

- Security review, speed measurements, large-text and screen-reader checks.
- Test on real Android and iOS devices.
- Create the production backend, email sender, backups and a tested restore.
- Final app name, icon, IDs, signing, privacy policy, terms and store listings.
- A web page where someone without the app can ask for account deletion. Google Play asks for one next to deletion inside the app; check its current rules.
- On the web, some bakery-page text is missing for screen readers although the app describes it. Find the cause.

**Status:** everything that can be done without the owner's accounts and phones is done. Left: the online project, legal texts, store accounts and the tests on real phones, in the order of [go-live.md](go-live.md).

**Depends on:** all earlier phases.
**Done when:** a signed build passes the whole order journey on real devices against the production backend.

## After launch: plans and billing (M10)

Starts only when plans, prices and limits are decided (decision D4).

## What the owner needs to provide

| Phase | Needed |
|---|---|
| 1 | Confirmation that the exposed Supabase secret key was replaced. Access to the hosted development project, or approval to use a local test backend only |
| 2 | Quote validity period (D6) |
| 5 | Firebase project; Apple developer account for iOS push |
| 6 | Who handles reports (D8) |
| 7 | What to keep after an account is deleted (D7) |
| 8 | Store accounts, a Mac or macOS build service for iOS, test devices, legal texts |
