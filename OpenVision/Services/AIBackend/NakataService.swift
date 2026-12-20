// OpenVision - NakataService.swift
// The Mac mini Nakata agent gateway (`nakata-gateway`, POST /v1/messages): a full agent with the
// workspace, tools and memory. Text only: the gateway has no image channel.

import Foundation

@MainActor
final class NakataService: ObservableObject {

    static let shared = NakataService()

    /// Agent runs can use tools for a while; the request isn't streamed.
    nonisolated static let requestTimeout: TimeInterval = 180

    var onAgentMessage: ((String) -> Void)?
    var onProcessingChanged: ((Bool) -> Void)?

    @Published private(set) var isConnected = false

    private var settings: AppSettings { SettingsManager.shared.settings }

    private init() {}

    nonisolated static func normalizedBaseURL(from raw: String) -> URL? { BackendURL.root(from: raw) }

    func connect() async throws {
        guard settings.isNakataConfigured else { throw BackendError.notConfigured("Nakata Gateway") }
        isConnected = true
    }

    func sendMessage(_ text: String, imageData: Data? = nil) async throws {
        let spoken = try await generateReply(text, imageData: imageData)
        onAgentMessage?(spoken)
    }

    func generateReply(_ text: String, imageData: Data? = nil) async throws -> String {
        guard settings.isNakataConfigured, let root = Self.normalizedBaseURL(from: settings.nakataServerURL) else {
            throw BackendError.notConfigured("Nakata Gateway")
        }
        onProcessingChanged?(true)
        defer { onProcessingChanged?(false) }

        let profile = settings.nakataProfile.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = Self.requestBody(
            text: text, conversationId: Self.conversationId(),
            requestId: UUID().uuidString, profile: profile.isEmpty ? "default" : profile
        )
        let (data, response) = try await BackendHTTP.post(
            root.appendingPathComponent("v1/messages"),
            body: try JSONSerialization.data(withJSONObject: body),
            headers: BackendHTTP.bearer(settings.nakataAuthToken),
            timeout: Self.requestTimeout
        )
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let reply = try Self.decodeReply(data, status: status)
        let spoken = ChatGPTSubscription.capForSpeech(reply)
        ConversationContext.shared.record(user: text, assistant: spoken)
        return spoken
    }

    // MARK: - Wire format

    nonisolated static func requestBody(text: String, conversationId: String, requestId: String, profile: String) -> [String: Any] {
        ["text": text, "conversation_id": conversationId, "request_id": requestId, "profile": profile]
    }

    /// `{ "ok": true, "result": "..." }` → result. `{ "ok": false, "error": "..." }` or a non-2xx → throws.
    nonisolated static func decodeReply(_ data: Data, status: Int) throws -> String {
        let json = BackendHTTP.json(data)
        let failure = (json?["error"] as? String) ?? CloudChat.errorMessage(from: data)
        guard (200...299).contains(status) else { throw BackendError.http(status, failure) }
        guard json?["ok"] as? Bool == true else { throw BackendError.http(status, failure ?? "Nakata Gateway reported a failure.") }
        guard let result = (json?["result"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !result.isEmpty else {
            throw BackendError.badResponse("Nakata Gateway")
        }
        return result
    }

    /// One stable conversation per install so the agent keeps the glasses thread across launches.
    nonisolated static func conversationId() -> String {
        let key = "ov.nakataConversationId"
        if let existing = UserDefaults.standard.string(forKey: key), !existing.isEmpty { return existing }
        let created = "glasses-" + UUID().uuidString.lowercased()
        UserDefaults.standard.set(created, forKey: key)
        return created
    }

    /// GET /health (public on the gateway).
    nonisolated static func testConnection(serverURL: String, token: String) async throws {
        guard let root = normalizedBaseURL(from: serverURL) else { throw BackendError.notConfigured("Nakata Gateway") }
        _ = try await BackendHTTP.get(root.appendingPathComponent("health"), headers: BackendHTTP.bearer(token))
    }
}
