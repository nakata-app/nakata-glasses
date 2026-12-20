// OpenVision - ClaudeService.swift
// Anthropic Claude through the native Messages API: glasses camera frames as base64 image blocks,
// conversation history, and the same tool loop (web search + native tools) the OpenAI backend has.

import Foundation
import UIKit

@MainActor
final class ClaudeService: ObservableObject {

    static let shared = ClaudeService()

    nonisolated static let requestTimeout: TimeInterval = 90
    nonisolated static let anthropicVersion = "2023-06-01"
    nonisolated static let maxTokens = 1024

    var onAgentMessage: ((String) -> Void)?
    var onProcessingChanged: ((Bool) -> Void)?

    @Published private(set) var isConnected = false

    private var settings: AppSettings { SettingsManager.shared.settings }

    private init() {}

    func connect() async throws {
        guard settings.isClaudeConfigured else { throw BackendError.notConfigured("Claude") }
        isConnected = true
    }

    func sendMessage(_ text: String, imageData: Data? = nil) async throws {
        let spoken = try await generateReply(text, imageData: imageData)
        onAgentMessage?(spoken)
    }

    func generateReply(_ text: String, imageData: Data? = nil) async throws -> String {
        guard settings.isClaudeConfigured, let root = BackendURL.root(from: settings.claudeBaseURL) else {
            throw BackendError.notConfigured("Claude")
        }
        NativeToolContext.shared.set(text)
        onProcessingChanged?(true)
        defer { onProcessingChanged?(false) }

        var messages: [[String: Any]] = ConversationContext.shared.turns.map { ["role": $0.role, "content": $0.content] }
        var userContent: [[String: Any]] = []
        if let imageData {
            userContent.append([
                "type": "image",
                "source": ["type": "base64", "media_type": "image/jpeg", "data": imageData.base64EncodedString()],
            ])
        }
        userContent.append(["type": "text", "text": text.isEmpty ? "Describe what you see." : text])
        messages.append(["role": "user", "content": userContent])

        let reply = try await run(root: root, system: CloudChat.systemPrompt(), messages: messages,
                                  tools: Self.anthropicTools(from: CloudChat.toolSpecs()))
        let spoken = ChatGPTSubscription.capForSpeech(reply)
        ConversationContext.shared.record(user: text, assistant: spoken)
        return spoken
    }

    /// One-off text generation (meeting summaries): no history, tools or camera.
    func completeText(system: String, prompt: String) async throws -> String? {
        guard settings.isClaudeConfigured, let root = BackendURL.root(from: settings.claudeBaseURL) else {
            throw BackendError.notConfigured("Claude")
        }
        return try await run(root: root, system: system,
                             messages: [["role": "user", "content": prompt]], tools: [])
    }

    // MARK: - Messages loop

    private func run(root: URL, system: String, messages initial: [[String: Any]], tools: [[String: Any]]) async throws -> String {
        var messages = initial
        let url = root.appendingPathComponent("v1/messages")
        let headers = ["x-api-key": settings.claudeAPIKey, "anthropic-version": Self.anthropicVersion]

        for _ in 0..<4 {
            var body: [String: Any] = [
                "model": settings.claudeModel, "max_tokens": Self.maxTokens,
                "system": system, "messages": messages,
            ]
            if !tools.isEmpty { body["tools"] = tools }
            let (data, response) = try await BackendHTTP.post(
                url, body: try JSONSerialization.data(withJSONObject: body),
                headers: headers, timeout: Self.requestTimeout, retry: true
            )
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard (200...299).contains(status) else {
                let detail = CloudChat.errorMessage(from: data) ?? "HTTP \(status)"
                NSLog("[Claude] request failed: %@", detail)
                throw CloudChatError.api("Claude", detail)
            }
            let blocks = Self.contentBlocks(from: data)

            let toolUses = blocks.filter { $0["type"] as? String == "tool_use" }
            if !toolUses.isEmpty {
                messages.append(["role": "assistant", "content": blocks])
                var results: [[String: Any]] = []
                for use in toolUses {
                    let name = use["name"] as? String ?? ""
                    let input = use["input"] as? [String: Any] ?? [:]
                    let arguments = (try? JSONSerialization.data(withJSONObject: input))
                        .flatMap { String(data: $0, encoding: .utf8) }
                    let output = await CloudChat.runTool(name, arguments: arguments)
                    results.append(["type": "tool_result", "tool_use_id": use["id"] as? String ?? "", "content": output])
                }
                messages.append(["role": "user", "content": results])
                continue
            }

            let reply = Self.text(from: blocks)
            guard !reply.isEmpty else { throw CloudChatError.emptyReply("Claude") }
            return reply
        }
        throw CloudChatError.api("Claude", "tool loop didn't converge")
    }

    // MARK: - Wire format

    /// Chat Completions tool specs → Anthropic tools (name, description, input_schema).
    nonisolated static func anthropicTools(from specs: [[String: Any]]) -> [[String: Any]] {
        specs.compactMap { spec in
            guard let function = spec["function"] as? [String: Any], let name = function["name"] as? String else { return nil }
            return [
                "name": name,
                "description": function["description"] as? String ?? "",
                "input_schema": function["parameters"] as? [String: Any] ?? ["type": "object", "properties": [String: Any]()],
            ]
        }
    }

    nonisolated static func contentBlocks(from data: Data) -> [[String: Any]] {
        BackendHTTP.json(data)?["content"] as? [[String: Any]] ?? []
    }

    nonisolated static func text(from blocks: [[String: Any]]) -> String {
        blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
