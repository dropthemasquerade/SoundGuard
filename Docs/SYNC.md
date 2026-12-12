# SoundGuard Sync (client-api)

This folder wires SoundGuard to `https://admin.huangliji.tech/v1/hlj/client/soundguard`.

## Auth (install-and-go — PUBLIC repo)

1. **No Token required at install.** On first launch the app creates a Keychain-backed device UUID and a unique Bearer token `sg_dev_<uuid>` (`DeviceCredentialStore`). Every client-api request sends `Authorization: Bearer <token>`, `X-SG-Device-Id`, and `X-SG-Bundle-Id`.
2. HMAC signing is **optional**. If `SG_SIGNING_SECRET` / Settings signing secret is empty, requests go without `X-SG-Signature` (server TOFU / per-device token mode). Providing a signing secret still works for builds that need it.
3. Optional override: copy `Config/Secrets.xcconfig.example` → `Config/Secrets.xcconfig` and set `SG_API_TOKEN` / `SG_SIGNING_SECRET` for a shared build token. Manual / bundled values win over the auto device token.
4. Keep https URLs as `https:/$()/host/...` inside any `.xcconfig` — plain `https://` is truncated because `//` starts a comment.
5. Settings shows Device ID + masked auto Token (read-only). Override fields remain optional.

## Capabilities

- Per-device Bearer token (auto) + optional HMAC-SHA256 (`Authorization` + `X-SG-*`) matching `API_CONTRACT.md`
- Connectivity probe (`GET /soundguard/ping`) + NWPathMonitor (online / weak / offline / auth failed)
- Durable pending queue (survives restart); audio uses chunked resume (128 KB / 64 KB on weak)
- Voice LISTEN FOR / SPEECH LOG always keeps the clip and syncs audio even when ASR is empty or the target did not match
- Every sample carries `location` + `location_source` (manual / gps) for super-admin search
- Device register / heartbeat + pull of `desired_config` and remote targets
