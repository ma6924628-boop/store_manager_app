# Supabase Edge API

Deploy this function as `api` with Supabase CLI. Required secrets:
- `SUPABASE_URL`
- `SUPABASE_SERVICE_ROLE_KEY` (server only)
- `OWNER_BOOTSTRAP_SECRET` (one-time protected store bootstrap; do not put in the mobile app)

Actions: `bootstrap_store` (header `x-owner-bootstrap-secret`), `pair_device`, `create_join_code`, `list_devices`, `revoke_device`, `push_event`, `pull_events`.

Worker join codes are hashed in the database, expire, have a use limit, and are rotated by revoking previous active codes. The QR should contain only the store UUID. Device credentials are returned once and must be stored using secure device storage.

Important: bootstrap_store is an operator-only provisioning action. It must be invoked by the shop owner only through a trusted setup process; never embed the bootstrap secret in the APK. Configure Edge Function rate limits/WAF before production. Add audit logging and stricter owner-device recovery before public release.

Cloud push/pull is an API foundation only. The Flutter app still needs an atomic SQLite outbox, secure token storage, sync cursor, conflict resolution, QR scanner/generator, and LAN transport before multi-device sync is functional.
