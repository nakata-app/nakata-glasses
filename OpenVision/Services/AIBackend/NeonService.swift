// OpenVision - NeonService.swift
// Gemini 4 Neon (Google AI Pro OAuth) through the Mac mini bridge (bridge/neon-glasses-bridge.ts):
// an OpenAI-compatible endpoint that runs the signed-in Antigravity (`agy`) session and accepts
// the glasses camera frame as an image_url data URL.

import Foundation
import UIKit

@MainActor
final class NeonService: ObservableObject {

    static let shared = NeonService()

    nonisolated static let requestTimeout: TimeInterval = 120

    /// Called with the assistant's reply text (spoken via TTS by VoiceAgentView).
    var onAgentMessage: ((String) -> Void)?
    /// Called when processing starts/stops (drives the thinking/listening state).
    var onProcessingChanged: ((Bool) -> Void)?

    @Published private(set) var isConnected = false

    private var settings: AppSettings { SettingsManager.shared.settings }

    private init() {}

    nonisolated static func normalizedBaseURL(from raw: String) -> URL? { BackendURL.root(from: raw) }

    /// Stateless HTTP: "connect" only validates the configuration.
    func connect() async throws {
        guard settings.isNeonConfigured else { throw BackendError.notConfigured("Gemini Neon") }
        isConnected = true
    }

    func sendMessage(_ text: String, imageData: Data? = nil) async throws {
        let spoken = try await generateReply(text, imageData: imageData)
        onAgentMessage?(spoken)
    }

    func generateReply(_ text: String, imageData: Data? = nil, overrideBaseURL: String? = nil) async throws -> String {
        let roots: [URL]
        if let overrideBaseURL, let explicit = Self.normalizedBaseURL(from: overrideBaseURL) {
            roots = [explicit]
        } else {
            roots = await MacBridgeResolver.shared.orderedRoots(preferred: settings.neonBridgeURL)
        }
        guard let root = roots.first else {
            throw BackendError.notConfigured("Gemini Neon")
        }
        let model = settings.neonModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gemini-4-neon-medium" : settings.neonModel
        onProcessingChanged?(true)
        defer { onProcessingChanged?(false) }

        let url = root.appendingPathComponent("v1/chat/completions")
        let headers = BackendHTTP.bearer(settings.neonAuthToken)
        let reply = try await CloudChat.chatCompletionsReply(
            text: text, imageData: imageData, model: model, label: "Gemini Neon",
            system: CloudChat.systemPrompt(),
            offerTools: true, maxTokens: nil
        ) { body in
            // No retry: a repeated turn would run the bridge's agent a second time.
            try await BackendHTTP.post(url, body: body, headers: headers, timeout: Self.requestTimeout)
        }
        let spoken = ChatGPTSubscription.capForSpeech(reply)
        ConversationContext.shared.record(user: text, assistant: spoken)
        return spoken
    }

    /// One-off text generation (meeting summaries): no history, tools or camera.
    func completeText(system: String, prompt: String) async throws -> String? {
        guard settings.isNeonConfigured, let root = Self.normalizedBaseURL(from: settings.neonBridgeURL) else {
            throw BackendError.notConfigured("Gemini Neon")
        }
        let url = root.appendingPathComponent("v1/chat/completions")
        let headers = BackendHTTP.bearer(settings.neonAuthToken)
        return try await PlainCompletion.chat(model: settings.neonModel, system: system, prompt: prompt, label: "Gemini Neon") { body in
            try await BackendHTTP.post(url, body: body, headers: headers, timeout: 180)
        }
    }

    // MARK: - Bridge checks

    /// GET /health, then the model list. Returns the model ids the bridge offers.
    nonisolated static func testConnection(baseURL: String, token: String) async throws -> [String] {
        guard let root = normalizedBaseURL(from: baseURL) else { throw BackendError.notConfigured("Gemini Neon") }
        _ = try await BackendHTTP.get(root.appendingPathComponent("health"))
        return try await fetchModels(baseURL: baseURL, token: token)
    }

    nonisolated static func fetchModels(baseURL: String, token: String) async throws -> [String] {
        guard let root = normalizedBaseURL(from: baseURL) else { throw BackendError.notConfigured("Gemini Neon") }
        let data = try await BackendHTTP.get(root.appendingPathComponent("v1/models"), headers: BackendHTTP.bearer(token))
        return parseModelIDs(data)
    }

    nonisolated static func parseModelIDs(_ data: Data) -> [String] {
        let entries = BackendHTTP.json(data)?["data"] as? [[String: Any]] ?? []
        return entries.compactMap { $0["id"] as? String }
    }
}
