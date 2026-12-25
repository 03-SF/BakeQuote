# Server functions: what the owner sets up

Two small programs run next to the database. Both answer only callers that send the header `x-job-secret` with the value of the secret `JOB_SECRET`: one long random text, set once in the project's function secrets.

## Removing the files of deleted accounts

Until this runs online, the app says that accounts cannot be deleted right now.

1. Deploy `supabase/functions/remove-files` and set `JOB_SECRET`.
2. Call it from a scheduled job every 10 minutes, with the `x-job-secret` header. If it has not run for a day, deletion turns itself off.
3. Test with a throwaway account that has a profile photo: delete it in the app, wait for the next run, and check in the Storage page that the photo is gone.

## Push notifications

The app, the database and the sender are written and tested against a stand-in for Google. Nothing has been sent to a real phone. Until the steps below are done, the app hides push and shows notifications only inside the app.

1. Create a Firebase project. Add an Android app with the ID `dev.bakequote.bakequote_mobile`, and an iOS app with the Runner bundle ID.
2. Put these four values from the Firebase app settings in the app's build configuration, next to `SUPABASE_URL`: `FIREBASE_API_KEY`, `FIREBASE_APP_ID` (different for Android and iOS), `FIREBASE_SENDER_ID`, `FIREBASE_PROJECT_ID`. They identify the project and are not secrets.
3. In Firebase, create a service account key that may send messages. This file **is a secret**. Never put it in the repository or the app.
4. Deploy `supabase/functions/send-push` and give it the secret `FIREBASE_SERVICE_ACCOUNT` (the whole file from step 3).
5. In the Supabase project, call the function with the `x-job-secret` header:
   - from a database webhook on inserts into `public.push_outbox`, so pushes leave at once;
   - from a scheduled job every minute, which retries failed ones.
6. iOS only: with an Apple developer account, create an APNs key, upload it to Firebase, and turn on the Push Notifications capability in Xcode.
7. Test on a real Android phone and a real iPhone: app open, in the background and closed; tap a push; sign out and check that nothing more arrives.
