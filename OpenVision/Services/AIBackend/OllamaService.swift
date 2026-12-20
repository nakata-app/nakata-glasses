// OpenVision - OllamaService.swift
// Local / LAN / Tailscale Ollama through its OpenAI-compatible /v1/chat/completions endpoint.
// The API key is optional (a keyless local server works); vision models receive the glasses frame.

import Foundation
import UIKit

@MainActor
final class OllamaService: ObservableObject {

    static let shared = OllamaService()

    nonisolated static let requestTimeout: TimeInterval = 180

    var onAgentMessage: ((String) -> Void)?
    var onProcessingChanged: ((Bool) -> Void)?

    @Published private(set) var isConnected = false

    private var settings: AppSettings { SettingsManager.shared.settings }

    private init() {}

    nonisolated static func normalizedBaseURL(from raw: String) -> URL? { BackendURL.root(from: raw) }

    func connect() async throws {
        guard settings.isOllamaConfigured else { throw BackendError.notConfigured("Ollama") }
        isConnected = true
    }

    func sendMessage(_ text: String, imageData: Data? = nil) async throws {
        guard settings.isOllamaConfigured, let root = Self.normalizedBaseURL(from: settings.ollamaBaseURL) else {
            throw BackendError.notConfigured("Ollama")
        }
        onProcessingChanged?(true)
        defer { onProcessingChanged?(false) }

        let url = root.appendingPathComponent("v1/chat/completions")
        let headers = BackendHTTP.bearer(settings.ollamaAPIKey)
        let reply = try await CloudChat.chatCompletionsReply(
            text: text, imageData: imageData, model: settings.ollamaModel, label: "Ollama",
            system: BackendPrompts.glassesVoice(custom: settings.userPrompt),
            offerTools: false, maxTokens: nil
        ) { body in
            try await BackendHTTP.post(url, body: body, headers: headers, timeout: Self.requestTimeout, retry: true)
        }
        let spoken = ChatGPTSubscription.capForSpeech(reply)
        ConversationContext.shared.record(user: text, assistant: spoken)
        onAgentMessage?(spoken)
    }

    func completeText(system: String, prompt: String) async throws -> String? {
        guard settings.isOllamaConfigured, let root = Self.normalizedBaseURL(from: settings.ollamaBaseURL) else {
            throw BackendError.notConfigured("Ollama")
        }
        let url = root.appendingPathComponent("v1/chat/completions")
        let headers = BackendHTTP.bearer(settings.ollamaAPIKey)
        return try await PlainCompletion.chat(model: settings.ollamaModel, system: system, prompt: prompt, label: "Ollama") { body in
            try await BackendHTTP.post(url, body: body, headers: headers, timeout: 300, retry: true)
        }
    }

    // MARK: - Live model list

    /// {root}/api/tags (Ollama native), falling back to {root}/v1/models (OpenAI-compatible).
    nonisolated static func fetchModels(baseURL: String, apiKey: String) async throws -> [String] {
        guard let root = normalizedBaseURL(from: baseURL) else { throw BackendError.notConfigured("Ollama") }
        let headers = BackendHTTP.bearer(apiKey)
        if let data = try? await BackendHTTP.get(root.appendingPathComponent("api/tags"), headers: headers) {
            let names = parseTags(data)
            if !names.isEmpty { return names }
        }
        let data = try await BackendHTTP.get(root.appendingPathComponent("v1/models"), headers: headers)
        return NeonService.parseModelIDs(data)
    }

    nonisolated static func parseTags(_ data: Data) -> [String] {
        let models = BackendHTTP.json(data)?["models"] as? [[String: Any]] ?? []
        return models.compactMap { $0["name"] as? String }
    }
}
