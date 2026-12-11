# SoundGuard review server

手机只连这个服务。它负责压缩片段的上传和下载，再把字节镜像到 fileserver，把测到的数字交给 ai-gateway。网关看不到波形。

本地已经锁定的告警不会被云端取消。明确否定（confidence ≥ 0.75）才丢弃。其余情况在片段满 10 分钟时告警。

```bash
cd server
export REVIEW_TOKEN=replace-me
export FILESERVER_URL=http://fileserver:8080
export FILESERVER_TOKEN=internal-token
export AI_GATEWAY_URL=http://ai-gateway:8080
export AI_GATEWAY_TOKEN=internal-token
go run ./cmd/soundguard-review
```

默认监听 `:8780`。数据在 `DATA_DIR`（默认 `data/`）。

| 方法 | 路径 | 作用 |
| --- | --- | --- |
| POST | `/v1/clips` | multipart：`meta` JSON（含 `sound_kind`）+ `file`（zlib WAV 或 WAV） |
| GET | `/v1/clips/{id}` | 下载保存的字节 |
| GET | `/v1/reviews?device_id=` | 手机轮询结论 |
| GET | `/healthz` | 不鉴权 |

`REVIEW_TOKEN` 非空时，`/v1` 需要 `Authorization: Bearer`。fileserver 与 ai-gateway 用 `X-Internal-Token`。

fileserver 要有独立的 `POST /rpc/fs/blob` 和 `GET /rpc/fs/blob/{id}`，不要走图片上传。ai-gateway 的复核入口是 `POST /rpc/sound-match/review`。

App 里 SYS → CLOUD REVIEW 填写 `http://<这台机器>:8780`（局域网）或 https 地址。同一页上的 DEVICE 要能对上 `device_id`。
