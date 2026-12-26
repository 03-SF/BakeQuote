# Going live

Every step from today's code to an app in the stores, in order. Steps 1 to 5 need no store account. Commands are for PowerShell on Windows, in the project folder; on a Mac write `npx` instead of `npx.cmd`.

Nothing here has been done yet on a real online project. The steps were tried on a test copy of the backend, except where it says so.

## 1. Decide what can never change

| What | Now | Note |
|---|---|---|
| Android app ID | `dev.bakequote.bakequote_mobile` | Permanent after the first upload |
| iOS app ID | `dev.bakequote.bakequoteMobile` | Permanent after the first upload |
| Name and icon | BakeQuote, [docs/store/icon-512.png](store/icon-512.png) | Can change later. Check that nobody else owns the name |
| Example photos in `assets/images` | Rights unknown | They ship inside the app. Confirm that you may use them, or have them replaced ([assets/README.md](../assets/README.md)) |
| Terms and privacy policy | Do not exist | [store/privacy-facts.md](store/privacy-facts.md) lists the facts for whoever writes them |

## 2. Create the production backend

1. Create a **new** Supabase project. Keep the development project for trying things. The paid Pro plan is the safer choice: free projects are paused after a week without use and have no automatic backups ([Supabase](https://supabase.com/kb/faqs/platform/free-plan-backups)).
2. Copy the database into it. Check that the project shown is the new one before the last command. It must list 24 changes, the last one `20270101000100`.

   ```powershell
   npx.cmd --yes supabase@2.122.0 login
   npx.cmd --yes supabase@2.122.0 link --project-ref <new project>
   npx.cmd --yes supabase@2.122.0 db push --dry-run
   npx.cmd --yes supabase@2.122.0 db push
   ```

3. Never run `supabase config push`. It would copy test settings with localhost addresses.
4. In the dashboard, under Authentication:

   | Setting | Value |
   |---|---|
   | Email sign-up and "Confirm email" | On |
   | Minimum password length | 8 |
   | Secure password change, secure email change | On |
   | Leaked password protection | On, if your plan has it |
   | Site URL | Your own web address |
   | Redirect URLs | `dev.bakequote.mobile://auth/verify` and `dev.bakequote.mobile://auth/reset`, nothing else |

## 3. Set up email

Supabase's own sender allows two emails an hour, so nobody could register. Get an account with an email service, prove to it that you own your domain, and enter its details under Authentication → Emails → SMTP. After that the limit is 30 an hour until you raise it ([Supabase](https://supabase.com/docs/guides/auth/auth-smtp)). Turn off "link tracking" in the email service; it can break the confirmation links.

## 4. Start the two server functions

`remove-files` is required: without it nobody can delete an account. `send-push` is only needed for push notifications, after the Firebase steps in [server-functions.md](server-functions.md).

1. Make one random text of 40 characters or more, for example with a password manager. Save it in the dashboard under Edge Functions → Secrets as `JOB_SECRET`.
2. Deploy:

   ```powershell
   npx.cmd --yes supabase@2.122.0 functions deploy remove-files
   npx.cmd --yes supabase@2.122.0 functions deploy send-push
   ```

3. Open [supabase/schedules.sql](../supabase/schedules.sql), copy it into the dashboard's SQL editor, fill in the project address and the same random text there, and run it. Do not save the filled-in copy in this folder.
4. After ten minutes run `select * from public.server_jobs;`. `remove-files` must be there with the current time.

Then add yourself as support operator: [support-guide.md](support-guide.md).

## 5. Put four pages on the web

Any web host works, as long as the addresses start with `https`.

- **Terms of use** and **privacy policy**. New users agree to them when they register.
- **Bakery links**: [site/bakery.html](../site/bakery.html). Chat apps such as WhatsApp usually make only `https` links tappable, so a baker shares this page and it opens the app. Add the two store addresses at the top of its script once the app is published.
- **Account deletion**: [site/delete-account.html](../site/delete-account.html). Google Play asks for this page. Fill in the three values at the top of its script: the project address, the publishable key and your support email. Then delete a throwaway account with it.

## 6. Build the app

1. Copy `config/production.example.json` to `config/production.json` and fill it in. `BAKERY_PAGE` is the full address of the bakery page. Leave the `FIREBASE` values empty if push is not set up. Git ignores the file.
2. Once only, make your signing key. Keep the file and its password in two safe places; every later update needs them.

   ```powershell
   keytool -genkeypair -v -keystore "$HOME\bakequote-upload.jks" -alias upload -keyalg RSA -keysize 2048 -validity 10000
   ```

3. Create `android/key.properties`, which Git also ignores:

   ```
   storeFile=C:/Users/<you>/bakequote-upload.jks
   storePassword=...
   keyAlias=upload
   keyPassword=...
   ```

4. Build. The script stops if a setting is missing, because Flutter alone would silently build the preview with example data.

   ```powershell
   python scripts/build_release.py phone
   python scripts/build_release.py android
   ```

   `phone` makes a file you can install yourself, `android` the one for Google Play. Raise the number after the `+` in `pubspec.yaml` before every upload.
5. iPhone needs a Mac or a Mac build service, and an Apple developer account. Copy `config/production.json` to `config/production-ios.json`, use the iOS values from Firebase, choose your team under Signing in Xcode, and run `python3 scripts/build_release.py ios`. The iOS app compiles on GitHub, but was never signed or started.

## 7. Test on real phones

Go through [store/phone-tests.md](store/phone-tests.md) with the `phone` build. This is what finishes Phase 8.

## 8. Publish

Texts and form answers are drafted in [store/listing.md](store/listing.md) and [store/privacy-facts.md](store/privacy-facts.md).

**Google Play**

- A personal developer account made after 13 November 2023 first needs a closed test with 12 testers for 14 days in a row ([Google](https://support.google.com/googleplay/android-developer/answer/14151465?hl=en)). Start this early.
- The deletion page goes into the Data safety form ([Google](https://support.google.com/googleplay/android-developer/answer/13327111?hl=en)).
- New apps must target Android 16, API level 36 ([Google](https://support.google.com/googleplay/android-developer/answer/11926878?hl=en)). This app does.

**App Store**

- A privacy policy address is required ([Apple](https://developer.apple.com/help/app-store-connect/reference/app-information/app-privacy/)).
- **Risk:** for apps where people write to each other, guideline 1.2 asks for reporting, blocking and also a way to filter objectionable content ([Apple](https://developer.apple.com/app-store/review/guidelines/)). BakeQuote has the first two and no filter.

Both stores want to try the app. Give them one customer and one baker account with an example bakery.

## 9. Backups

Supabase Pro saves the database daily and keeps seven days, **without the photos** ([Supabase](https://supabase.com/docs/guides/platform/backups)). `scripts/backup.py` saves accounts, data and photos together. It was tested on the test backend: save, wipe, restore, and every table and file matched. It has not been used on an online project or on Windows.

Save a copy regularly, and always before applying new database changes. It needs the PostgreSQL 17 programs `pg_dump` and `psql`.

```powershell
$env:BACKUP_DATABASE_URL = Read-Host "Session pooler address, with password"
$env:BACKUP_API_URL = Read-Host "Project address"
$env:BACKUP_SECRET_KEY = Read-Host "Secret key"
python scripts/backup.py save D:\BakeQuoteCopies\2027-01-15
python scripts/backup.py check D:\BakeQuoteCopies\2027-01-15
```

A copy holds everybody's personal data. Keep it only on an encrypted drive, and delete old copies.

**If the data is damaged but the project still exists,** use Supabase's own restore in the dashboard.

**If the project is gone:**

1. Do steps 2 to 4 again with a new project, using the same database version as the copy. Do not register anyone.
2. Set the three values to the new project and run `python scripts/backup.py restore <folder>`. It ends with "Everything matches".
3. People sign in again with their old password.
4. Accounts deleted after the copy was made are back. Delete them again.
5. The new project has a new address, so the app and the deletion page need it and the app needs an update in the stores. A custom domain for the backend, a paid Supabase option, avoids that ([Supabase](https://supabase.com/docs/guides/platform/custom-domains)). Decide before launch.

Do one practice restore into a spare project before launch.

## 10. Later updates

Save a copy, apply the database changes, then publish the app. Old versions of the app stay in use for weeks, so a database change must keep working with them.
