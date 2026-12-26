# Backend for development

| You want | Read |
|---|---|
| A test backend on your own computer | [README](../README.md), "Run it with a local backend" |
| The online development project | [hosted-development-setup.md](hosted-development-setup.md) |
| The real backend for customers | [go-live.md](go-live.md) |

Rules for all of them:

- `npx supabase db reset` deletes everything. Use it only with `--local`.
- Database changes are new files in `supabase/migrations`. Never edit one that has been applied.
- The app gets the publishable key only. Secret keys never go into the app, the repository or a chat.
- Keep email confirmation on. Links in emails must come back to `dev.bakequote.mobile://auth/verify` or `/reset`, on the phone that asked for them.
- On an Android phone connected by cable, `adb reverse tcp:54321 tcp:54321` lets the app reach a backend on the computer.

The longer notes of the old project, with its older test scripts, are in the Git history of this file.
