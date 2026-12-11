# SoundGuard Sync (client-api)

This folder wires SoundGuard to `https://admin.huangliji.tech/v1/hlj/client/soundguard`.

## Local secrets (PUBLIC repo — never commit real values)

1. Copy `Config/Secrets.xcconfig.example` → `Config/Secrets.xcconfig`
2. Fill in `SG_API_TOKEN` and `SG_SIGNING_SECRET` (match server `soundguard.api_token` / `soundguard.signing_secret`)
3. Keep the backend URL as `SG_BACKEND_URL = https:/$()/admin.huangliji.tech/v1/hlj/client` — in `.xcconfig`, `//` starts a comment, so a plain `https://...` is truncated to `https:`. The empty `$()` breaks the comment token.
4. Run `python3 scripts/generate_xcodeproj.py` (or just open Xcode; the example is already the base config until the real file exists)
5. Build & run. Token/secret also live in the iOS Keychain after first launch; Settings → SPEECH LOG → BACKEND ANALYZE can override them. If an older build saved `https:` as the URL, relaunch once — SettingsStore auto-heals invalid hosts.

## Capabilities

- HMAC-SHA256 request signing (`Authorization` + `X-SG-*` headers) matching `API_CONTRACT.md`
- Connectivity probe (`GET /soundguard/ping`) + NWPathMonitor (online / weak / offline / auth failed)
- Durable pending queue (survives restart); audio uses chunked resume (128 KB / 64 KB on weak)
- Every sample carries `location` + `location_source` (manual / gps) for super-admin search
- Device register / heartbeat + pull of `desired_config` and remote targets
