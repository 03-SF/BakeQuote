# BakeQuote

A phone app where customers order custom cakes from a bakery, agree on an exact price, and follow the order to delivery. Bakers manage their menu, calendar, quotes and orders in the same app.

Built with Flutter (Android and iOS) and Supabase.

- [What the app must do](docs/requirements.md)
- [Phases of work](docs/phases.md)
- [Current status and test results](docs/project-status.md)
- [How it is built](docs/architecture.md)

## Try it without a backend

Needs Flutter 3.41.1. Shows example data only.

```bash
flutter pub get
flutter run -d chrome --dart-define=APP_MODE=preview
```

## Run it with a local backend

Needs Docker and Node.js.

```bash
npx supabase@2.122.0 start
```

Copy `config/web.example.json` to `config/local.json`. Set `SUPABASE_URL` to `http://127.0.0.1:54321` and `SUPABASE_PUBLISHABLE_KEY` to the publishable key the command above printed. Then:

```bash
flutter run -d chrome --web-port 7357 --dart-define-from-file=config/local.json
```

Verification emails are caught at `http://127.0.0.1:54324`; nothing is really sent.

## Tests

`.github/workflows/tests.yml` runs all of these on every push, plus an Android debug build.

| Command | What it checks |
|---|---|
| `flutter analyze` and `flutter test` | App code and screens, with simulated data |
| `node scripts/sql-test/verify.mjs` | Database rules in a small in-memory database (first run `npm ci --prefix scripts/sql-test`) |
| `npx supabase@2.122.0 test db` | Database permissions |
| `python3 scripts/verify_journey.py` | Every order path with three real accounts on the local backend |
| `BQ_ACCOUNTS=<file> flutter test test_live` | The app's own data code on the same backend (`<file>` comes from `verify_journey.py --accounts-file <file>`) |
