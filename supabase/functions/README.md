# Supabase Edge API

Deploy this function as `api` with the Supabase CLI from the repository root:

```bash
supabase functions deploy api --project-ref ivojohpkneiovbwqzjkv
```

Supabase provides `SUPABASE_URL` and the legacy `SUPABASE_SERVICE_ROLE_KEY` environment variables to hosted Edge Functions automatically. The service-role key bypasses Row Level Security and must remain server-side; never put it in Flutter, GitHub, or the APK.

Add this custom Edge Function secret in the Supabase Dashboard before deployment:
- `OWNER_BOOTSTRAP_SECRET` (a long random operator-only secret; never put it in Flutter or the APK)

Actions: `bootstrap_store` (header `x-owner-bootstrap-secret`), `pair_device`, `create_join_code`, `list_devices`, `revoke_device`, `push_event`, and `pull_events`.

Device pairing uses a manually entered join code only. There is no QR workflow. Join codes are hashed in the database, expire, have a use limit, and are rotated by revoking previous active codes. Device credentials are returned once and must be stored using secure device storage.

## Security and readiness

- `bootstrap_store` is an operator-only provisioning action. It must be invoked only through a trusted setup process. Never embed its secret in the mobile app.
- Do not expose the service-role key or bootstrap secret to clients.
- Configure rate limiting and abuse protection before production.
- Review owner-device recovery, audit logging, authorization, and data-access policies before production.
- The current API is a backend foundation, not a completed production sync system.

## Remaining client and sync work

The Flutter app still needs an atomic SQLite outbox, secure device-token storage, a sync cursor, retry handling, conflict resolution (especially for stock/inventory), and integration tests before cloud sync is functional. Local-network (LAN) transport is a separate later phase. Keep SQLite local on each device; do not copy database files between devices.
