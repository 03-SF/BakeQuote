# Push notifications: what the owner sets up

The app, the database and the sender are written and tested against a stand-in for Google. Nothing has been sent to a real phone. Until the steps below are done, the app hides push and shows notifications only inside the app.

1. Create a Firebase project. Add an Android app with the ID `dev.bakequote.bakequote_mobile`, and an iOS app with the Runner bundle ID.
2. Put these four values from the Firebase app settings in the app's build configuration, next to `SUPABASE_URL`: `FIREBASE_API_KEY`, `FIREBASE_APP_ID` (different for Android and iOS), `FIREBASE_SENDER_ID`, `FIREBASE_PROJECT_ID`. They identify the project and are not secrets.
3. In Firebase, create a service account key that may send messages. This file **is a secret**. Never put it in the repository or the app.
4. Deploy `supabase/functions/send-push` and give it two secrets: `FIREBASE_SERVICE_ACCOUNT` (the whole file from step 3) and `PUSH_SECRET` (a long random text).
5. In the Supabase project, call the function with the header `x-push-secret`:
   - from a database webhook on inserts into `public.push_outbox`, so pushes leave at once;
   - from a scheduled job every minute, which retries failed ones.
6. iOS only: with an Apple developer account, create an APNs key, upload it to Firebase, and turn on the Push Notifications capability in Xcode.
7. Test on a real Android phone and a real iPhone: app open, in the background and closed; tap a push; sign out and check that nothing more arrives.
