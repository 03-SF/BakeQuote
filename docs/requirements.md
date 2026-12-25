# BakeQuote: requirements and modules

Status: **draft for owner review** (2026-12-25). Nothing here is final until the open decisions at the end are answered.

Sources: the requirements, decisions and code in `03-SF/bakequote-order-studio`. Items marked **New** are proposals that were not in that project.

## 1. Product

BakeQuote lets home and small bakeries take custom cake and cupcake orders. A customer opens a bakery by code or link, customizes a product, and sends a request. The baker replies with an exact quote, the customer agrees, and the baker confirms and produces the order.

**Roles**

| Role | Can do |
|---|---|
| Customer | Find a bakery, request an order, agree to a quote, track the order, message, review |
| Baker | Run one bakery: menu, prices, availability, quotes, orders, customers |
| Support operator (**New**) | Handle reports and account deletion requests |

**Already decided**

- English only. Prices in PKR, stored as whole paisa.
- No offline mode. Drafts and typed input still survive a lost connection.
- Order path: Confirmed → Baking → Ready → Delivered. The old "Decorating" step is dropped.
- The app takes no order payments. Advances are only a record of money received elsewhere.
- Bakeries are found by code or link; there is no public marketplace.

## 2. Modules

"Existing code" describes the old repo: **Written** (code exists), **Partial**, or **Missing**. Written does not mean proven with real accounts.
Priority: **Must** is needed for the first release, **Should** is wanted soon after, **Later** can wait. Priorities are proposals.

### M1. Accounts and profiles

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| ACC-1 | Register with email and password, and verify the email | Must | Written |
| ACC-2 | Log in, log out, reset the password, stay signed in | Must | Written |
| ACC-3 | Choose customer or baker at first sign-in | Must | Written |
| ACC-4 | Edit name, phone and a private profile photo | Must | Written |
| ACC-5 | Delete the account from inside the app | Must | Missing (disabled) |
| ACC-6 | Export own data | Later | Partial (shown on screen) |

### M2. Bakery setup and catalog

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| CAT-1 | Edit the bakery name, description, area, contact, logo and cover | Must | Written |
| CAT-2 | Activate the bakery once required details are complete, and share its code or link | Must | Written |
| CAT-3 | Add cakes (by weight) and cupcakes (by pack), with photos and prices | Must | Written |
| CAT-4 | Add flavours, finishes and extras, each with its own charge | Must | Written |
| CAT-5 | Offer pickup, delivery or both, with delivery zones, fees and minimum order | Must | Written |
| CAT-6 | Turn products and options off without affecting past orders | Must | Written |

### M3. Availability

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| AVL-1 | Set lead time, daily capacity and bakery timezone | Must | Written |
| AVL-2 | Block and unblock dates | Must | Written |
| AVL-3 | Show customers which dates are open, full or blocked | Must | Written |
| AVL-4 | Show orders on the baker's calendar | Should | Partial |

### M4. Finding a bakery

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| DSC-1 | Open a bakery by code or shared link, including through login | Must | Written |
| DSC-2 | View the bakery profile, menu, prices and delivery areas | Must | Written |
| DSC-3 | Save bakeries and see recent ones | Should | Written |
| DSC-4 | See a bakery's reviews and average rating | Should | Missing |

### M5. Order requests

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| REQ-1 | Choose product, size, quantity, flavour, finish and extras | Must | Written |
| REQ-2 | Choose date, pickup or delivery, and contact details | Must | Written |
| REQ-3 | Describe a custom design and attach up to 3 private reference images | Must | Written |
| REQ-4 | Save a draft and return to it | Must | Written |
| REQ-5 | See an estimate, then submit it as a Pending request | Must | Written |

### M6. Quotes and order progress

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| ORD-1 | Baker sends an exact quote and can revise it with a reason | Must | Written |
| ORD-2 | Customer agrees to the current quote; a revision cancels earlier agreement | Must | Written |
| ORD-3 | Baker confirms with a due time, which takes up capacity | Must | Written |
| ORD-4 | Baker moves the order through Baking, Ready and Delivered | Must | Written |
| ORD-5 | Customer withdraws, or baker declines, a Pending request | Must | Written |
| ORD-6 | Baker reschedules; customer requests cancellation and baker decides | Must | Written |
| ORD-7 | Both sides see status, quote history and order events | Must | Written |
| ORD-8 | Enter quotes in rupees, not paisa (**New**) | Must | Missing |
| ORD-9 | Quotes have an expiry date (**New**) | Should | Missing |

### M7. Baker operations

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| OPS-1 | Today view of confirmed work and waiting requests | Must | Written |
| OPS-2 | Add a manual order for a phone or walk-in customer | Must | Written |
| OPS-3 | Keep private notes on an order | Must | Written |
| OPS-4 | Record advances and see the remaining balance | Must | Partial |
| OPS-5 | Search and filter orders by status, date and customer | Must | Partial (Active/Past only) |
| OPS-6 | Keep, view and edit private customer contacts | Should | Partial (save only) |

### M8. Messages and notifications

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| MSG-1 | Text chat between customer and baker inside an order | Must | Written |
| MSG-2 | Messages tab listing conversations with unread counts | Must | Missing |
| MSG-3 | New messages appear without a manual refresh | Should | Missing |
| MSG-4 | Share images in chat | Should | Partial (uploads blocked) |
| MSG-5 | In-app notifications list | Must | Partial (inside an order only) |
| MSG-6 | Push notifications for requests, quotes, status changes and messages | Must | Missing |

### M9. Reviews and safety

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| SAF-1 | Customer reviews their own delivered order, once | Should | Written |
| SAF-2 | Report an order or conversation, and block a participant | Must | Written |
| SAF-3 | A support operator can see and act on reports (**New**) | Must | Missing |

### M10. Plans and billing

| ID | Requirement | Priority | Existing code |
|---|---|---|---|
| BIL-1 | Baker plans with limits, bought through Apple or Google | Later | Partial (tables only) |
| BIL-2 | Restore purchases, and handle renewal and expiry | Later | Missing |

## 3. Rules every module must follow

1. The server calculates prices. Totals sent by the app are never trusted.
2. An order keeps the prices and options it was placed with, even if the menu changes.
3. Pending requests do not take capacity. Confirmation rechecks it, so two orders cannot take the last slot.
4. Confirmation needs the customer's agreement to the current quote. Manual orders are the exception.
5. Chat never changes a price or confirms an order.
6. Manual orders never create a customer account or conversation.
7. Private notes, contacts, reference images and exact pickup addresses are never public. A customer sees the pickup address only in their own order.
8. Repeating an action after a lost connection must not create duplicates.

## 4. Quality requirements

| Area | Requirement |
|---|---|
| Security | Every table and file has access rules, tested with one customer and two separate bakers |
| Secrets | No secret keys in the app or in Git |
| Images | JPEG, PNG or WebP, up to 5 MB each |
| Accessibility | Works with large text and screen readers |
| Speed (proposed) | Cold start within 3 s; first signed-in screen and menu each within 2 s, for 95% of loads on a mid-range Android phone |
| Recovery | Database backups exist and a restore has been tested before launch |

## 5. Build order

Each step depends on the ones before it.

| Step | Modules | Done when |
|---|---|---|
| 1 | M1 Accounts | A customer and two bakers can sign up, and cannot see each other's data |
| 2 | M2 Catalog, M3 Availability | A baker can publish a bakery with a menu and open dates |
| 3 | M4 Finding a bakery, M5 Requests | A customer can open that bakery and submit a request |
| 4 | M6 Quotes and progress | One order goes from request to Delivered between real accounts |
| 5 | M7 Baker operations | A baker can run a day's work, including manual orders |
| 6 | M8 Messages, M9 Safety | Both sides are notified, can chat, and can report a problem |
| 7 | Release | Account deletion, backups, real-device tests and store setup are complete |
| 8 | M10 Billing | After launch, once plans and prices are decided |

## 6. Open decisions

| # | Question | Recommendation |
|---|---|---|
| D1 | Reuse the old code or start again? | Reuse it: move the Flutter app and database into this repo, leave the web demo behind |
| D2 | Can one account be both customer and baker? | Not in the first release |
| D3 | One bakery per baker, or teams and several bakeries? | One baker, one bakery |
| D4 | Is billing in the first release? | No, launch free |
| D5 | Does capacity count orders, or size of work? | One order uses one slot |
| D6 | How long is a quote valid? | 3 days, adjustable by the baker |
| D7 | What happens to order records when an account is deleted? | Remove personal details, keep the anonymous order for the other party; confirm the legal position |
| D8 | Who handles reports at launch? | You, through a simple restricted tool |
| D9 | Is a customer website needed? | Not in the first release |
