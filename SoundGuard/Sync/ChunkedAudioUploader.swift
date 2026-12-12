import Foundation

/// Pure chunk math for resumable audio uploads (unit tested).
enum ChunkPlanner {
    static let normalChunk = 128 * 1024
    static let weakChunk = 64 * 1024

    static func chunkSize(constrained: Bool) -> Int {
        constrained ? weakChunk : normalChunk
    }

    static func chunkCount(totalSize: Int, chunkSize: Int) -> Int {
        guard totalSize > 0, chunkSize > 0 else { return 0 }
        return (totalSize + chunkSize - 1) / chunkSize
    }

    static func range(index: Int, chunkSize: Int, totalSize: Int) -> Range<Int> {
        guard chunkSize > 0, totalSize > 0 else { return 0..<0 }
        let start = min(index * chunkSize, totalSize)
        let end = min(start + chunkSize, totalSize)
        return start..<end
    }

    /// Indices still missing on the server given the set it already received.
    static func missing(received: [Int], total: Int) -> [Int] {
        guard total > 0 else { return [] }
        let have = Set(received)
        return (0..<total).filter { !have.contains($0) }
    }

    /// Exponential backoff with a ceiling, in seconds.
    static func backoff(attempt: Int, base: Double = 0.5, cap: Double = 20) -> Double {
        let value = base * pow(2.0, Double(max(0, attempt)))
        return min(value, cap)
    }
}

/// Drives the init -> PUT chunks -> resume (GET) -> complete flow against client-api,
/// resuming only the missing chunks after a weak-network drop.
struct ChunkedAudioUploader {
    let config: BackendConfig
    var session: URLSession = .shared

    struct Meta: Sendable {
        var clientRecordID: String
        var capturedAt: Date
        var filename: String
        var mime: String
        var transcript: String
        var targets: String
        var locale: String
        var device: DeviceSnapshot
        var location: LocationTag
    }

    /// Errors carry the HTTP status / server message so the UI can show why an upload failed (t394u).
    enum UploadError: Error, LocalizedError {
        case badResponse
        case http(step: String, status: Int, message: String)
        case network(step: String, message: String)
        case missingChunksAfterRetry(last: String)
        case aborted

        var errorDescription: String? {
            switch self {
            case .badResponse: return "服务器响应无效"
            case .http(let step, let status, let message):
                return "上传失败 [\(step)] HTTP \(status)" + (message.isEmpty ? "" : "：\(message)")
            case .network(let step, let message): return "上传失败 [\(step)] 网络错误：\(message)"
            case .missingChunksAfterRetry(let last): return "分片上传多次重试仍失败：\(last)"
            case .aborted: return "上传已中止"
            }
        }
    }

    /// Short server-provided reason from an error body ({"error": "..."} or raw text).
    static func serverMessage(_ data: Data) -> String {
        if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let text = json["error"] as? String { return text }
            if let text = json["message"] as? String { return text }
        }
        return String(String(decoding: data.prefix(160), as: UTF8.self).filter { !$0.isNewline })
    }

    /// Uploads `data` as chunks, resuming an existing upload id when provided.
    func upload(data: Data, chunkSize: Int, meta: Meta, existingUploadID: String? = nil) async throws -> [String: Any] {
        let total = data.count
        let size = max(1, chunkSize)
        let count = ChunkPlanner.chunkCount(totalSize: total, chunkSize: size)

        var uploadID = existingUploadID ?? ""
        var received: [Int] = []

        if uploadID.isEmpty {
            uploadID = try await initUpload(total: total, chunks: count, chunkSize: size, sha: RequestSigner.hexSHA256(data), meta: meta)
        } else {
            received = try await fetchReceived(uploadID: uploadID)
        }

        var attempt = 0
        var lastFailure = ""
        while true {
            let missing = ChunkPlanner.missing(received: received, total: count)
            if missing.isEmpty { break }
            for index in missing {
                let bounds = ChunkPlanner.range(index: index, chunkSize: size, totalSize: total)
                let slice = data.subdata(in: bounds)
                switch await putChunk(uploadID: uploadID, index: index, chunk: slice) {
                case .success: received.append(index)
                case .failure(let error): lastFailure = error.localizedDescription
                }
            }
            if ChunkPlanner.missing(received: received, total: count).isEmpty { break }
            attempt += 1
            if attempt > 6 { throw UploadError.missingChunksAfterRetry(last: lastFailure) }
            try? await Task.sleep(nanoseconds: UInt64(ChunkPlanner.backoff(attempt: attempt) * 1_000_000_000))
            received = (try? await fetchReceived(uploadID: uploadID)) ?? received
        }
        return try await complete(uploadID: uploadID)
    }

    private func initUpload(total: Int, chunks: Int, chunkSize: Int, sha: String, meta: Meta) async throws -> String {
        var body: [String: Any] = [
            "device_id": config.deviceID,
            "client_record_id": meta.clientRecordID,
            "total_size": total,
            "total_chunks": chunks,
            "chunk_size": chunkSize,
            "sha256": sha,
            "filename": meta.filename,
            "mime": meta.mime,
            "captured_at": ISO8601.string(meta.capturedAt),
            "device_name": meta.device.name,
            "device_model": meta.device.model,
            "device_source": meta.device.source,
            "transcript": meta.transcript,
            "targets": meta.targets,
            "locale": meta.locale
        ]
        meta.location.apply(to: &body)
        guard let request = SoundGuardAPI.request(
            config: config, method: "POST", path: "soundguard/uploads/init",
            body: SoundGuardAPI.jsonBody(body)
        ) else { throw SoundGuardAPI.APIError.badURL }
        let response = try await send(request, step: "init")
        let json = SoundGuardAPI.unwrap(response.data)
        guard let id = json["upload_id"] as? String, !id.isEmpty else { throw UploadError.badResponse }
        return id
    }

    private func send(_ request: URLRequest, step: String) async throws -> SoundGuardAPI.Response {
        switch await SoundGuardAPI.send(request, session: session) {
        case .failure(let error):
            throw UploadError.network(step: step, message: error.localizedDescription)
        case .success(let response):
            guard response.ok else {
                throw UploadError.http(step: step, status: response.status, message: Self.serverMessage(response.data))
            }
            return response
        }
    }

    private func fetchReceived(uploadID: String) async throws -> [Int] {
        guard let request = SoundGuardAPI.request(
            config: config, method: "GET", path: "soundguard/uploads/\(uploadID)",
            query: [URLQueryItem(name: "device_id", value: config.deviceID)]
        ) else { throw SoundGuardAPI.APIError.badURL }
        let result = await SoundGuardAPI.send(request, session: session)
        guard case .success(let response) = result, response.ok else { return [] }
        let json = SoundGuardAPI.unwrap(response.data)
        if let got = json["received_chunks"] as? [Int] { return got }
        if let got = json["received_chunks"] as? [NSNumber] { return got.map { $0.intValue } }
        return []
    }

    private func putChunk(uploadID: String, index: Int, chunk: Data) async -> Result<Void, UploadError> {
        guard let request = SoundGuardAPI.request(
            config: config, method: "PUT", path: "soundguard/uploads/\(uploadID)/chunks/\(index)",
            query: [URLQueryItem(name: "device_id", value: config.deviceID)],
            body: chunk, contentType: "application/octet-stream"
        ) else { return .failure(.badResponse) }
        do {
            _ = try await send(request, step: "chunk \(index)")
            return .success(())
        } catch let error as UploadError {
            return .failure(error)
        } catch {
            return .failure(.network(step: "chunk \(index)", message: error.localizedDescription))
        }
    }

    private func complete(uploadID: String) async throws -> [String: Any] {
        guard let request = SoundGuardAPI.request(
            config: config, method: "POST", path: "soundguard/uploads/\(uploadID)/complete",
            query: [URLQueryItem(name: "device_id", value: config.deviceID)],
            body: Data("{}".utf8)
        ) else { throw SoundGuardAPI.APIError.badURL }
        let response = try await send(request, step: "complete")
        return SoundGuardAPI.unwrap(response.data)
    }
}
