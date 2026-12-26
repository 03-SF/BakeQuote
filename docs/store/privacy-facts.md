# Privacy: what the app really does

Facts from the code and database, for whoever writes the privacy policy and fills in the store forms. This is **not** a privacy policy and not legal advice.

## What is stored

| Data | From | Who can see it |
|---|---|---|
| Name, email, password (scrambled), optional phone number and photo | Everyone | The person. The name also on orders |
| Date, cake choices, cake message, instructions, delivery address, phone number and photos of an order | Customer | The customer and that bakery |
| Messages and photos in an order | Both | The two people. Support operators read the messages of a **reported** order, no photos |
| Prices, agreements, dates, and money the baker says was received | Both | The two people |
| Reviews | Customer | Everyone who opens the bakery page: stars, words, product and date, no name |
| Bakery name, description, photos, area, menu, prices, free days | Baker | Everyone with the bakery's code or link who is signed in |
| Exact pickup address | Baker | Customers with an order there |
| Contacts the baker types: name, phone number, notes | Baker | The baker. These people may not know about it |
| Private notes on orders | Baker | The baker |
| Reports and blocks | Both | The person; reports also support operators |
| Saved and recently opened bakeries, unfinished requests | Customer | The person |
| Push address of the phone | People who turn push on | Nobody |
| Internet address and type of device at sign-in | Everyone, kept by Supabase | People who run the project |

People with access to the Supabase project can see everything except passwords.

**Not collected:** location from the phone, the phone's contact list, payment cards, advertising IDs, usage statistics or crash reports. No ads. Nothing is sold.

## Companies that handle the data

| Company | Gets |
|---|---|
| Supabase | Everything above, in the region chosen for the project |
| The email service you choose | Email addresses and the confirmation emails |
| Google (Firebase), only if push is on | The push address of the phone and the notification text: the other person's name, the product and what happened. Never a message, address or phone number |
| Apple, only for push to iPhones | The same |

Traffic between the app and Supabase is encrypted. Messages are not end-to-end encrypted.

## Deleting

A person can delete their account in the app and on a web page. It happens at once. Photo files follow within about ten minutes.

- **Gone:** login, profile, saved bakeries, drafts, messages, photos, and the name, phone number, address, cake message and instructions on orders. For a bakery also its page, menu, calendar, contacts, notes and orders it added itself.
- **Stays with the other person:** the order with the cake, options, date, price and money received; the stars of a review without its words; what a baker typed in contacts or notes.
- **Stays for support:** reports, without the reporter's name.
- **Backups** still hold deleted data until they are deleted.

Orders that are never deleted by anyone are kept without a time limit.

## The owner must decide

1. Who is responsible: legal name, address and contact email.
2. Which country's law applies, and whether bakeries must keep customer details for tax.
3. How long backups are kept.
4. The lowest age for using the app. The app does not ask for an age.
5. When an account is suspended, and how to object.

## Google Play: Data safety form (draft)

Check each answer against the form's own definitions ([Google](https://support.google.com/googleplay/android-developer/answer/10787469?hl=en)).

| Question | Draft answer |
|---|---|
| Collects data? | Yes |
| Personal info | Name, email, address, phone number, user IDs |
| Messages | Other in-app messages |
| Photos and videos | Photos |
| Financial info | Purchase history (orders and prices). No payment information |
| App activity | Other user-generated content: requests, reviews, notes |
| Device or other IDs | Yes, if push is on |
| Purpose | App functionality and account management |
| Shared with others? | No sharing with other companies beyond those working for you. Order details go to the other person in the order because the customer sends them |
| Encrypted on the way? | Yes |
| Can people ask for deletion? | Yes, with the address of the deletion page |

## App Store: App privacy (draft)

All of it is linked to the person, used only for "App Functionality" and not used for tracking ([Apple](https://developer.apple.com/app-store/app-privacy-details/)).

| Category | Types |
|---|---|
| Contact info | Name, email address, phone number, physical address |
| User content | Emails or text messages (the order chat), photos or videos, customer support (reports), other user content |
| Purchases | Purchase history |
| Identifiers | User ID; device ID if push is on |
