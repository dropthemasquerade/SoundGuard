# SoundGuard Sync (client-api)

This folder wires SoundGuard to `https://admin.huangliji.tech/v1/hlj/client/soundguard`.

## Local secrets (PUBLIC repo — never commit real values)

1. Copy `Config/Secrets.xcconfig.example` → `Config/Secrets.xcconfig`
2. Fill in `SG_API_TOKEN` and `SG_SIGNING_SECRET` (match server `soundguard.api_token` / `soundguard.signing_secret`)
3. Rebuild. `Config/Base.xcconfig` (tracked) already sets the backend URL / bundle id and ends with `#include? "Secrets.xcconfig"`, so Xcode loads your local secrets automatically — no project setting to change.
4. Keep https URLs as `https:/$()/host/...` inside any `.xcconfig` — plain `https://` is truncated because `//` starts a comment.
5. Token/secret are seeded into the Keychain on first launch. Empty Settings fields fall back to the compile-time bundled values, so an internal build with Secrets filled in syncs without typing credentials.

## Capabilities

- HMAC-SHA256 request signing (`Authorization` + `X-SG-*` headers) matching `API_CONTRACT.md`
- Connectivity probe (`GET /soundguard/ping`) + NWPathMonitor (online / weak / offline / auth failed)
- Durable pending queue (survives restart); audio uses chunked resume (128 KB / 64 KB on weak)
- Voice LISTEN FOR / SPEECH LOG always keeps the clip and syncs audio even when ASR is empty or the target did not match
- Every sample carries `location` + `location_source` (manual / gps) for super-admin search
- Device register / heartbeat + pull of `desired_config` and remote targets
