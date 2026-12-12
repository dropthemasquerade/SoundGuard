import Foundation
import Network

/// Combines NWPathMonitor (link type) with an authenticated `GET /soundguard/ping`
/// probe to classify connectivity and measure round-trip latency.
@MainActor
@Observable
final class ConnectivityMonitor {
    private(set) var pathAvailable = false
    /// False until NWPathMonitor delivered its first update; uploads are attempted while unknown.
    private(set) var pathKnown = false
    private(set) var isConstrained = false
    private(set) var isExpensive = false
    private(set) var status: ConnectivityStatus = .unknown
    private(set) var rttMs: Int?
    private(set) var authOK = false
    private(set) var lastCheckedAt: Date?
    private(set) var lastError: String?
    private(set) var isChecking = false

    /// Fired when the link transitions from unavailable to available so callers can
    /// resume pending uploads.
    var onReconnect: (() -> Void)?

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "soundguard.connectivity")
    private var started = false

    func start() {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            let constrained = path.isConstrained
            let expensive = path.isExpensive
            Task { @MainActor in
                self?.applyPath(available: available, constrained: constrained, expensive: expensive)
            }
        }
        monitor.start(queue: queue)
    }

    func stop() {
        monitor.cancel()
        started = false
    }

    /// Chunk size for resumable uploads: smaller on weak/metered links to avoid drops.
    var preferredChunkSize: Int {
        if !pathAvailable { return 64 * 1024 }
        if isConstrained || isExpensive || status == .weak { return 64 * 1024 }
        return 128 * 1024
    }

    private func applyPath(available: Bool, constrained: Bool, expensive: Bool) {
        let wasAvailable = pathAvailable
        pathKnown = true
        pathAvailable = available
        isConstrained = constrained
        isExpensive = expensive
        if !available {
            status = .offline
            authOK = false
        } else if status == .offline || status == .unknown {
            status = (constrained || expensive) ? .weak : .online
        }
        if available && !wasAvailable {
            onReconnect?()
        }
    }

    /// Probes /soundguard/ping, updating status, latency and auth state.
    func check(config: BackendConfig) async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        lastCheckedAt = Date()
        guard pathAvailable else {
            status = .offline
            authOK = false
            lastError = "无网络连接"
            return
        }
        let tokenMissing = config.token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let secretMissing = config.signingSecret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if tokenMissing {
            status = .authFailed
            authOK = false
            lastError = "未配置 API Token：请在 Config/Secrets.xcconfig 填写 SG_API_TOKEN 后重新编译，或在设置里粘贴 Token"
            return
        }
        guard let request = SoundGuardAPI.request(
            config: config, method: "GET", path: "soundguard/ping"
        ) else {
            lastError = "地址无效"
            return
        }
        let result = await SoundGuardAPI.send(request)
        switch result {
        case .failure(let error):
            status = .offline
            authOK = false
            lastError = error.localizedDescription
        case .success(let response):
            rttMs = response.rttMs
            if response.status == 401 || response.status == 403 {
                status = .authFailed
                authOK = false
                if secretMissing {
                    lastError = "鉴权失败 (HTTP \(response.status))：SG_SIGNING_SECRET 为空或与服务器不一致。请在 Config/Secrets.xcconfig 填写后重新编译"
                } else {
                    lastError = "鉴权失败 (HTTP \(response.status))：Token / 签名密钥与服务器 soundguard.api_token / signing_secret 不一致，或 Bundle Id 未在白名单"
                }
            } else if response.ok {
                authOK = true
                lastError = nil
                status = (isConstrained || isExpensive || response.rttMs > 1200) ? .weak : .online
            } else {
                authOK = false
                status = .weak
                lastError = "HTTP \(response.status)"
            }
        }
    }
}
