# Tests on real phones

None of these has been done. Use the `phone` build against the production backend, with at least one Android phone and one iPhone, and three accounts: a customer, a baker and a second customer.

| # | Do this | It must |
|---|---|---|
| 1 | Install and open the app | Show the sign-in page, not example data |
| 2 | Register, then open the email on the phone and tap the link | Open the app, signed in |
| 3 | Tap "Forgot password?" and use that email's link | Let you set a new password |
| 4 | Tap the terms and the privacy policy | Open your pages in the browser |
| 5 | As baker: set up a bakery with photos, a product, prices and the calendar | Be complete, with photos visible |
| 6 | Share the bakery by WhatsApp. On the other phone tap the link and then "Open in BakeQuote", with the app closed and with it open | Open that bakery |
| 7 | Customer sends a request with a photo; baker sends a price; customer agrees; baker confirms, then Baking, Ready, Delivered; customer reviews | Work to the end, each side seeing the other's step |
| 8 | Try to confirm two orders for the last free place of a day | Accept one |
| 9 | Send messages and a photo taken with the phone's camera | Arrive without a refresh |
| 10 | Turn on notifications; act on the other phone with this app open, in the background and closed; tap the notification | Arrive once and open the right order |
| 11 | Sign out, act on the other phone | Send nothing to the signed-out phone |
| 12 | Turn on airplane mode while sending a request and a message, then turn it off and try again | Say what went wrong, keep what you typed, and not send twice |
| 13 | Leave the app for an hour, open it again; restart the phone, open it again | Still be signed in, with fresh orders |
| 14 | Report an order and block the person; read the report as operator | Appear, and stop new messages |
| 15 | Account → Download my data | Save a file you can open |
| 16 | Delete the second customer's account in the app, and another one on the web page | Refuse sign-in afterwards; photos gone from Storage after ten minutes |
| 17 | Set the largest text size and do test 7 again | Stay readable, with every button reachable |
| 18 | Do test 7 with TalkBack (Android) or VoiceOver (iPhone) and without looking | Read out every button, field and message |
| 19 | On a mid-range Android phone, time ten starts from closed | Show the first page within 3 seconds, and the first signed-in page within 2 more |

Write down the phone model, system version, date and result of each. The app never uses the camera or the location itself; it opens the photo library.
