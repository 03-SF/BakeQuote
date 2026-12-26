# Project status

Updated 2026-12-26. Phases are defined in [phases.md](phases.md).

## Phase 8: Release preparation

**Not finished.** Everything that needs no account or phone of the owner is done on the local test backend. Nothing exists online yet, and nothing was tried on a real phone. The owner's steps are in [go-live.md](go-live.md).

- **Security:** two functions could be called without signing in, for no reason. Closed. The sign-in was kept in Android's own phone backups. Turned off.
- **Speed:** the unread counter took over 2 seconds with 60,000 orders. It now takes 0.05.
- **Accessibility:** every screen was opened at normal and double text size on a narrow phone. Cut-off texts, small buttons and pale colours were fixed.
- **Links:** a shared bakery link did not open the app. It does now, and bakers can share an `https` page that opens it.
- **Release:** new icon, signing, a build script that refuses wrong settings, agreement to the terms at registration.
- **Backup:** saves and restores accounts, data and photos.
- **Web pages:** account deletion and bakery links, in `site/`.
- **Papers:** privacy facts, store texts and a list of phone tests, in `docs/store/`. They are drafts. There are no terms and no privacy policy yet.

| Check (2026-12-26, Linux) | Result |
|---|---|
| `flutter test` (simulated data) | 119 passed |
| Modeled SQL | 168 passed |
| Database permissions (pgTAP) | 125 passed |
| Full journey over the real API | 226 passed |
| App data layer | 9 passed |
| Strangers calling every function, table and file store with other people's IDs | 30 passed |
| Every screen at 100% and 200% text, 320 pixels wide: overflow, button size, labels, contrast | Passed |
| Server functions against stand-ins; release settings | 5 and 18 passed |
| Backup: save, wipe, restore, compare; damaged copy; signing in afterwards | Passed |
| Scheduled calls of both server functions | Arrived with the right secret |
| Deletion page in a browser: wrong password, orders in the way, lost connection, success | Passed |
| Bakery link page in a browser: good, empty and hostile links | Passed |
| GitHub, last code change (`c99d173`): app tests, database tests, practice restore of a backup, Android debug build and signed release build | Passed |
| GitHub: iOS compile without signing (`e7bd953`) | Passed |
| Real phones, TalkBack, VoiceOver, push, real email, online project, online restore | **Not tested** |

**Speed**, 60,000 orders and 300,000 messages, on this computer without a real network: every call the screens make answers within 0.07 seconds. The data file of a bakery with 10,000 orders takes 1 second, deleting that bakery 2.

**Known leftovers**

- At double text size on a very narrow phone, some field labels end in "…".
- In web browsers, text that disappears and comes back can be missing for screen readers. This is a fault in Flutter's web version, not on phones. The bakery page now avoids it.
- There is no filter for offensive content, which Apple may ask for.

## Phase 7: Account deletion and data export

Finished on the **local test backend**.

- Account has "Download my data" and "Delete account". Deleting asks for the password, says what goes and what stays, and lists agreed orders that must be finished first.
- After deletion the login is gone, a search of the whole database finds none of the person's details, their photo files are removed, and the other person's orders still open.
- Faults fixed: the order history showed internal codes; an order of a deleted bakery could not load its schedule; saving the data file failed in browsers without a share menu.

| Check (2026-12-26, Linux) | Result |
|---|---|
| `flutter test` (simulated data) | 116 passed |
| Modeled SQL | 168 passed |
| Database permissions (pgTAP) | 115 passed |
| Full journey over the real API, including real files | 226 passed |
| App data layer | 9 passed |
| Server functions against stand-ins, and `remove-files` in the real server runtime (Deno) | 5 passed; started and answered |
| Deleting, a wrong password, the data file and the kept orders in a browser | Passed |
| Applying migrations `20261225000100` to `20261231000100` to a database with 17 older orders | Nothing lost; old accounts list, export and delete |
| GitHub: app tests, database tests, Android debug build (`a97305e`) | Passed |
| Saving the data file on a real phone | **Not tested** |

Online, deletion stays off until `remove-files` runs there: [server-functions.md](server-functions.md). The legal position is not confirmed ([decisions.md](decisions.md), Phase 7).

## Phase 6: Reviews and safety

Finished on the **local test backend**.

- Bakery pages show the average and the reviews. The baker sees the review on the order and gets a notification.
- Reporting asks for a reason and details. Blocked people are listed in Account and can be unblocked.
- Support operators read and act on reports inside the app: [support-guide.md](support-guide.md).
- Faults fixed: a blocked customer could still send that baker new requests; nobody could report after a block or block in a closed order; the review form stayed after a review was sent.

| Check (2026-12-26, Linux) | Result |
|---|---|
| `flutter test` (simulated data) | 112 passed |
| Modeled SQL | 167 passed |
| Database permissions (pgTAP) | 83 passed |
| Full journey over the real API | 178 passed |
| App data layer | 8 passed |
| Reviews, block, report and support pages in two browsers | Passed |

No operator exists yet on the online project.

## Phase 5: Notifications

Finished on the **local test backend**, except delivery to real phones.

- Each side is told about every important order change. A bell shows the unread count and opens the list.
- An order that is open on screen changes by itself when the other person acts. So do the order lists, the calendar and the day view.
- Push is written: phone registration, a queue with retries, and the sender. It needs the owner's Firebase project and, for iPhones, an Apple developer account: [server-functions.md](server-functions.md).

| Check (2026-12-26, Linux) | Result |
|---|---|
| `flutter test` (simulated data) | 106 passed |
| Modeled SQL | 167 passed |
| Database permissions (pgTAP) | 58 passed |
| Full journey over the real API | 152 passed |
| App data layer, including live delivery | 7 passed |
| Push sender against a stand-in for Google | 3 passed |
| Notifications and a self-updating order in two browsers | Passed |
| Push to a real phone | **Not tested** |

## Phase 4: Messages

Finished on the **local test backend**.

- The Messages tab lists conversations, newest first, with unread counts. The navigation bar shows the total.
- New messages and photos appear without a refresh. A third account can open neither.
- Faults fixed: a retried message could be sent twice; a block hid the whole conversation; closed orders hid their messages; only the newest 50 messages could be read.

| Check (2026-12-26, Linux) | Result |
|---|---|
| `flutter test` (simulated data) | 103 passed |
| Modeled SQL | 167 passed |
| Database permissions (pgTAP) | 42 passed |
| Full journey over the real API | 137 passed |
| App data layer, including live delivery to three listeners | 7 passed |
| Two people chatting with a photo in two browsers | Passed |

The live connection was not tested on a phone or a mobile network.

## Phase 3: Baker workspace

Finished on the **local test backend**.

- Orders can be searched by customer, phone, product or order number, filtered by status and date, and sorted. Longer lists load page by page.
- The baker's calendar is a month grid showing how many orders and new requests each date has. Choosing a date lists them.
- Contacts can be listed, searched, corrected and deleted, and one can be used when adding an order.
- Faults fixed: orders were listed in random order; saving a contact again erased its private notes; adding an order could not record what was ordered; a lost reply could add an order twice.

| Check (2026-12-26, Linux) | Result |
|---|---|
| `flutter test` (simulated data) | 97 passed |
| Modeled SQL | 167 passed |
| Database permissions (pgTAP) | 42 passed |
| Full journey over the real API, with 60 extra orders | 112 passed |
| App data layer against the same backend | 6 passed |
| Browser walkthrough as a baker with 70 orders | Passed |

## Phase 2: Prices, quotes and payments

Finished on the **local test backend**. The hosted Supabase project has not been touched.

- Quotes, manual order prices and money received are typed in rupees: `5800`, `5,800` or `5800.50`.
- A quote is valid for 3 days unless the baker chooses 1 to 30. After that the customer cannot agree to it until the baker sends a new one. If the customer agreed in time, the baker can still confirm.
- An order shows its price, the total received and the balance to collect, to both sides. The Today page shows the balance for each order.

### Faults found and fixed

| Fault | Effect |
|---|---|
| "Refresh from server" did not load a new quote | A customer with the order open could not agree to it |
| The Today page kept old prices and statuses after an order changed | It could still ask for money already received |
| The manual order form stayed filled in after saving | A second tap added a duplicate that took another slot |
| Errors about amounts were replaced by a general message | The baker was not told what was wrong |

### Test results (2026-12-26, Linux)

| Check | Result |
|---|---|
| `flutter test` (simulated data) | 93 passed |
| `flutter analyze`, `dart format` | Clean |
| Modeled SQL | 169 passed |
| Database permissions (pgTAP) | 42 passed |
| Backend configuration checks | 16 passed |
| Full journey over the real API, three accounts | 92 passed |
| App data layer against the same backend | 6 passed |
| Android debug build | Builds on GitHub; not installed on a phone |

The same checks passed on GitHub for this phase's commit.

Time cannot pass inside a test, so expiry was tested by moving the end of a quote to "now" in the test database.

Checked by hand in the web build with customer and baker signed in at once: quoting PKR 5,800 by typing 5,800, a quote expiring while the customer had it open, sending a new quote, agreeing, confirming, recording PKR 2,000 and seeing the balance, and paying a manual order in full.

Not checked: a real phone, iOS, and the hosted Supabase project.

## Phase 1: Move and prove the existing app

The order journey works between three accounts (one customer, two bakers) on a **local test backend**. The hosted Supabase project has not been touched.

### Faults found and fixed

| Fault | Effect |
|---|---|
| Manual orders lacked fields the app expected | One manual order stopped the baker's whole order list, and that order's page, from loading |
| Manual orders could not be cancelled | A cancelled walk-in kept its slot for that day |
| Advances were limited by the first estimate | A baker could not record an advance above the estimate even when the agreed price was higher |
| Day view showed the first estimate | The baker saw the wrong price for a quoted order |
| Day view listed declined and withdrawn requests | They looked like work to do |
| Bakery setup opened only from the Messages tab | A new baker had no visible way to start |
| Chat offered "Attach image", which the server always refuses | The button could only fail. It is hidden until Phase 4 |
| Screens mentioned old internal phases | Text such as "arrive in later phases" was shown to users |

The first five are fixed partly or wholly in migration `20261225000100_manual_orders_and_agreed_totals.sql`.

### Test results (2026-12-25, Linux)

| Check | Result |
|---|---|
| `flutter test` (simulated data) | 81 passed |
| `flutter analyze`, `dart format` | Clean |
| Modeled SQL | 160 passed |
| Database permissions (pgTAP) | 42 passed |
| Backend configuration checks | 16 passed |
| Full journey over the real API, three accounts | 80 passed |
| App data layer against the same backend | 5 passed |
| Android debug build | Builds on GitHub; not installed on a phone |

All of these also passed on GitHub for commit `2c733f9`, and now run on every push.

The journey covers sign-up with email verification, request to Delivered, withdraw, decline, reschedule, cancel, manual orders, chat, reporting, blocking, privacy between bakers, and five races for a last slot.

### Checked by hand in the web build (Chromium)

- Registering, opening the emailed link, choosing customer or baker, and resetting a password.
- Setting up and activating a bakery, and setting availability.
- Requesting a cake with a photo, quoting PKR 5,800, agreeing, confirming, and moving it to Delivered.
- Adding, opening and cancelling a manual order.
- Withdrawing, declining and rescheduling an order, and requesting and approving a cancellation.
- Sending chat messages both ways, reporting an order, and reviewing a delivered one.

One test product was corrected directly in the test database after the browser automation typed into the wrong fields.

### Not checked

- The app on a real Android or iOS phone, including opening email links there. iOS has not been built.
- Blocking a person through the screens. It is covered only through the API.
- The hosted Supabase project, and real email delivery.
- Whether the owner's computer has newer work than commit `a6fdd79`, which this repository was imported from.

### Before using the hosted project

Migrations `20261225000100`, `20261226000100`, `20261227000100`, `20261228000100`, `20261229000100` and `20261230000100` must be applied there. Without them, sending a quote fails, the baker's Today page fails as soon as that day has an order, and manual orders cannot be cancelled.
