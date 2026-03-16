import Foundation

final class RealtimeASRService {
    var onStatusChange: ((String) -> Void)?
    var onReady: ((RealtimeServerMessage) -> Void)?
    var onStarted: ((RealtimeServerMessage) -> Void)?
    var onPartial: ((RealtimeServerMessage) -> Void)?
    var onFinal: ((RealtimeServerMessage) -> Void)?
    var onError: ((String) -> Void)?

    private let streamName: String
    private let clientIdentityStore: ClientIdentityStore
    private let urlSession: URLSession

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var pingTask: Task<Void, Never>?

    private(set) var clientID: String
    private(set) var sessionID: String?
    private(set) var webSocketURL: URL?

    private var isStopping = false
    private var hasReceivedReady = false
    private var hasSentStart = false
    private var reconnectAttempt = 0

    init(
        streamName: String,
        clientIdentityStore: ClientIdentityStore = ClientIdentityStore()
    ) {
        self.streamName = streamName
        self.clientIdentityStore = clientIdentityStore
        self.clientID = clientIdentityStore.getOrCreateClientID()

        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        self.urlSession = URLSession(configuration: configuration)
    }

    var canSendAudio: Bool {
        webSocketTask != nil && hasSentStart
    }

    func connect(baseURLString: String) async throws {
        isStopping = false
        reconnectTask?.cancel()
        reconnectTask = nil
        clientID = clientIdentityStore.getOrCreateClientID()
        webSocketURL = try makeWebSocketURL(from: baseURLString, clientID: clientID)

        print("🆔 [\(streamName)] client_id: \(clientID)")
        try await openWebSocket(isReconnect: false)
    }

    func disconnect(sendFinalize: Bool) async {
        isStopping = true
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        pingTask = nil

        if sendFinalize, hasSentStart {
            do {
                try await sendJSON([
                    "type": "finalize"
                ])
                print("✅ [\(streamName)] finalize 已发送")
            } catch {
                print("⚠️ [\(streamName)] finalize 发送失败: \(error.localizedDescription)")
            }
        }

        closeSocket(code: .normalClosure)
        sessionID = nil
        hasReceivedReady = false
        hasSentStart = false
        reconnectAttempt = 0
        onStatusChange?("未连接")
    }

    func sendAudioChunk(_ data: Data) async {
        guard let task = webSocketTask, hasSentStart else { return }

        do {
            try await task.send(.data(data))
            print("🎧 [\(streamName)] 音频 chunk 已发送: \(data.count) bytes")
        } catch {
            await handleDisconnect(reason: "音频发送失败: \(error.localizedDescription)")
        }
    }

    private func openWebSocket(isReconnect: Bool) async throws {
        guard let webSocketURL else {
            throw RealtimeASRServiceError.invalidWebSocketURL
        }

        closeSocket(code: .goingAway)

        hasReceivedReady = false
        hasSentStart = false

        onStatusChange?(isReconnect ? "正在重连" : "正在建立连接")

        let task = urlSession.webSocketTask(with: webSocketURL)
        webSocketTask = task
        task.resume()
        startPingLoop(for: task)

        print("✅ [\(streamName)] WebSocket 已连接: \(webSocketURL.absoluteString)")

        receiveTask = Task { [weak self] in
            await self?.receiveMessages(for: task)
        }
    }

    private func receiveMessages(for task: URLSessionWebSocketTask) async {
        while !Task.isCancelled {
            do {
                let message = try await task.receive()

                guard task == webSocketTask else {
                    break
                }

                switch message {
                case .string(let text):
                    try await handleTextMessage(text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        try await handleTextMessage(text)
                    }
                @unknown default:
                    break
                }
            } catch {
                if Task.isCancelled || isStopping || task != webSocketTask {
                    break
                }

                await handleDisconnect(reason: "WebSocket 接收失败: \(error.localizedDescription)")
                break
            }
        }
    }

    private func handleTextMessage(_ text: String) async throws {
        let payload = Data(text.utf8)
        let message = try JSONDecoder().decode(RealtimeServerMessage.self, from: payload)

        switch message.type {
        case "ready":
            hasReceivedReady = true
            sessionID = message.sessionID
            onStatusChange?("服务端就绪")
            onReady?(message)
            print("✅ [\(streamName)] 收到 ready, session_id: \(message.sessionID ?? "-"), client_id: \(message.clientID ?? clientID)")
            try await sendStartMessage()

        case "started":
            hasSentStart = true
            reconnectAttempt = 0
            onStatusChange?("实时转写中")
            onStarted?(message)
            print("✅ [\(streamName)] 收到 started")

        case "partial":
            onPartial?(message)
            print("📝 [\(streamName)] 收到 partial")

        case "final":
            onFinal?(message)
            print("✅ [\(streamName)] 收到 final")

        case "pong":
            print("🏓 [\(streamName)] 收到 pong")

        case "error":
            let messageText = message.text?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "服务端返回错误"
            onError?(messageText)
            print("❌ [\(streamName)] 收到 error: \(messageText)")

        default:
            break
        }
    }

    private func sendStartMessage() async throws {
        guard hasReceivedReady, !hasSentStart else { return }

        try await sendJSON([
            "type": "start",
            "sample_rate": 16_000,
            "language": "Chinese",
            "channels": 1,
            "sample_width": 2,
            "audio_format": "pcm_s16le",
            "context": ""
        ])

        print("✅ [\(streamName)] start 已发送")
    }

    private func sendJSON(_ payload: [String: Any]) async throws {
        guard let task = webSocketTask else {
            throw RealtimeASRServiceError.notConnected
        }

        let data = try JSONSerialization.data(withJSONObject: payload)
        guard let text = String(data: data, encoding: .utf8) else {
            throw RealtimeASRServiceError.invalidPayload
        }

        try await task.send(.string(text))
    }

    private func handleDisconnect(reason: String) async {
        guard !isStopping else { return }

        print("⚠️ [\(streamName)] 连接中断: \(reason)")
        closeSocket(code: .goingAway)
        onError?(reason)
        onStatusChange?("连接中断，准备重连")
        scheduleReconnect(reason: reason)
    }

    private func scheduleReconnect(reason: String) {
        guard reconnectTask == nil else { return }
        guard webSocketURL != nil else { return }

        reconnectTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled && !self.isStopping {
                self.reconnectAttempt += 1
                let delay = min(pow(2.0, Double(self.reconnectAttempt - 1)), 5.0)
                print("🔁 [\(self.streamName)] 第 \(self.reconnectAttempt) 次重连，原因: \(reason)，\(Int(delay)) 秒后开始")

                try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))

                do {
                    try await self.openWebSocket(isReconnect: true)
                    self.reconnectTask = nil
                    return
                } catch {
                    self.onError?(error.localizedDescription)
                    self.onStatusChange?("重连失败，继续重试")
                }
            }

            self.reconnectTask = nil
        }
    }

    private func closeSocket(code: URLSessionWebSocketTask.CloseCode) {
        receiveTask?.cancel()
        receiveTask = nil
        pingTask?.cancel()
        pingTask = nil

        if let task = webSocketTask {
            task.cancel(with: code, reason: nil)
            print("🔘 [\(streamName)] 连接关闭")
        }

        webSocketTask = nil
        hasReceivedReady = false
        hasSentStart = false
    }

    private func startPingLoop(for task: URLSessionWebSocketTask) {
        pingTask?.cancel()

        pingTask = Task { [weak self] in
            guard let self else { return }

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 10_000_000_000)

                guard !Task.isCancelled else { break }
                guard !self.isStopping else { break }
                guard task == self.webSocketTask else { break }

                do {
                    try await self.sendPing(on: task)
                    print("🏓 [\(self.streamName)] ping")
                } catch {
                    await self.handleDisconnect(reason: "WebSocket ping 失败: \(error.localizedDescription)")
                    break
                }
            }
        }
    }

    private func sendPing(on task: URLSessionWebSocketTask) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            task.sendPing { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            }
        }
    }

    private func makeWebSocketURL(from rawValue: String, clientID: String) throws -> URL {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)

        guard !trimmed.isEmpty, !trimmed.contains("WINDOWS_IP") else {
            throw RealtimeASRServiceError.invalidBaseURL("请填写 Windows 服务地址，例如 http://192.168.1.10:8000")
        }

        let normalizedString: String
        if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") ||
            trimmed.hasPrefix("ws://") || trimmed.hasPrefix("wss://") {
            normalizedString = trimmed
        } else {
            normalizedString = "http://\(trimmed)"
        }

        guard var components = URLComponents(string: normalizedString),
              let host = components.host,
              !host.isEmpty else {
            throw RealtimeASRServiceError.invalidBaseURL("服务地址格式不正确")
        }

        switch components.scheme {
        case "https":
            components.scheme = "wss"
        case "http", nil:
            components.scheme = "ws"
        case "ws", "wss":
            break
        default:
            throw RealtimeASRServiceError.invalidBaseURL("服务地址必须使用 http、https、ws 或 wss")
        }

        components.path = normalizedWebSocketPath(from: components.path)
        components.queryItems = [
            URLQueryItem(name: "client_id", value: clientID)
        ]

        guard let url = components.url else {
            throw RealtimeASRServiceError.invalidWebSocketURL
        }

        return url
    }

    private func normalizedWebSocketPath(from rawPath: String) -> String {
        let trimmed = rawPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        if trimmed.isEmpty {
            return "/v1/realtime/ws"
        }

        if trimmed.hasSuffix("v1/realtime/ws") {
            return "/\(trimmed)"
        }

        if trimmed.hasSuffix("v1/realtime") {
            return "/\(trimmed)/ws"
        }

        if trimmed.hasSuffix("v1") {
            return "/\(trimmed)/realtime/ws"
        }

        return "/\(trimmed)/v1/realtime/ws"
    }
}

struct RealtimeServerMessage: Decodable {
    let type: String
    let sessionID: String?
    let clientID: String?
    let text: String?
    let finalText: String?
    let stablePartialText: String?
    let unstablePartialText: String?
    let vad: RealtimeVADPayload?

    enum CodingKeys: String, CodingKey {
        case type
        case sessionID = "session_id"
        case clientID = "client_id"
        case text
        case finalText = "final_text"
        case stablePartialText = "stable_partial_text"
        case unstablePartialText = "unstable_partial_text"
        case vad
    }
}

struct RealtimeVADPayload: Decodable {
    let trailingSilenceMS: Int?

    enum CodingKeys: String, CodingKey {
        case trailingSilenceMS = "trailing_silence_ms"
    }
}

private enum RealtimeASRServiceError: LocalizedError {
    case invalidBaseURL(String)
    case invalidWebSocketURL
    case invalidPayload
    case notConnected

    var errorDescription: String? {
        switch self {
        case .invalidBaseURL(let message):
            return message
        case .invalidWebSocketURL:
            return "无法生成 WebSocket 地址"
        case .invalidPayload:
            return "无法编码控制消息"
        case .notConnected:
            return "WebSocket 尚未连接"
        }
    }
}
