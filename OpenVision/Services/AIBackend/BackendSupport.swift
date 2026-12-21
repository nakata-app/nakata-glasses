// OpenVision - BackendSupport.swift
// Shared plumbing for the extra AI backends (Gemini Neon bridge, Claude, Ollama, Nakata Gateway):
// URL normalization, tiny HTTP helpers, the glasses voice prompt, and spoken model switching.

import Foundation

// MARK: - Errors

enum BackendError: LocalizedError {
    case notConfigured(String)
    case http(Int, String?)
    case badResponse(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured(let label): return "\(label) isn't configured. Open Settings → AI Backend."
        case .http(let status, let detail): return detail ?? "HTTP \(status)"
        case .badResponse(let label): return "\(label) returned an unexpected response."
        }
    }
}

// MARK: - URLs

enum BackendURL {
    /// The server root for whatever the user typed: `host:8788`, `http://host/v1`, a trailing slash,
    /// or a full `/v1/chat/completions` URL all reduce to `http(s)://host[:port]`. Nil when unusable.
    static func root(from raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if !text.contains("://") { text = "http://" + text }
        while text.hasSuffix("/") { text.removeLast() }
        for suffix in ["/v1/chat/completions", "/v1/messages", "/v1"] where text.hasSuffix(suffix) {
            text.removeLast(suffix.count)
            break
        }
        while text.hasSuffix("/") { text.removeLast() }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https", url.host != nil else { return nil }
        return url
    }
}

/// Races LAN (`192.168.0.14:8788`) and Tailscale (`100.84.4.35:8788`) `/health` probes in parallel
/// (1.2s fast probe, cached for 45s) so stepping outside onto 5G + Tailscale never blocks 8-20s
/// waiting for the unreachable home LAN IP to time out first.
actor MacBridgeResolver {
    static let shared = MacBridgeResolver()
    static let defaultEndpoints = ["http://192.168.0.14:8788", "http://100.84.4.35:8788"]

    private var cachedRoot: URL?
    private var cachedAt: Date = .distantPast
    private let cacheTTL: TimeInterval = 45

    func orderedRoots(preferred: String) async -> [URL] {
        var candidates: [URL] = []
        var seen = Set<String>()
        for raw in [preferred] + Self.defaultEndpoints {
            if let root = BackendURL.root(from: raw), seen.insert(root.absoluteString).inserted {
                candidates.append(root)
            }
        }
        guard candidates.count > 1 else { return candidates }

        if let hit = cachedRoot,
           Date().timeIntervalSince(cachedAt) < cacheTTL,
           candidates.contains(hit) {
            return [hit] + candidates.filter { $0 != hit }
        }

        let winner: URL? = await withTaskGroup(of: URL?.self) { group in
            for root in candidates {
                group.addTask {
                    var req = URLRequest(url: root.appendingPathComponent("health"))
                    req.timeoutInterval = 1.2
                    do {
                        let (_, resp) = try await URLSession.shared.data(for: req)
                        if (resp as? HTTPURLResponse)?.statusCode == 200 {
                            return root
                        }
                    } catch {}
                    return nil
                }
            }
            for await res in group {
                if let win = res {
                    group.cancelAll()
                    return win
                }
            }
            return nil
        }

        if let winner {
            cachedRoot = winner
            cachedAt = Date()
            return [winner] + candidates.filter { $0 != winner }
        }
        return candidates
    }
}

// MARK: - HTTP

enum BackendHTTP {
    static func bearer(_ token: String) -> [String: String] {
        token.isEmpty ? [:] : ["Authorization": "Bearer \(token)"]
    }

    static func get(_ url: URL, headers: [String: String] = [:], timeout: TimeInterval = 15) async throws -> Data {
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200...299).contains(status) else {
            throw BackendError.http(status, CloudChat.errorMessage(from: data))
        }
        return data
    }

    static func post(_ url: URL, body: Data, headers: [String: String], timeout: TimeInterval,
                     retry: Bool = false) async throws -> (Data, URLResponse) {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (key, value) in headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = body
        request.timeoutInterval = timeout
        if retry { return try await CloudChat.dataWithRetry(for: request) }
        return try await URLSession.shared.data(for: request)
    }

    static func json(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}

// MARK: - Prompts

enum BackendPrompts {
    /// System prompt for models that only talk (no tool loop): short, spoken, in the user's language.
    static func glassesVoice(custom: String) -> String {
        var parts = ["You are Nakata, a voice assistant speaking through Ray-Ban Meta smart glasses. Reply in 1-3 short spoken sentences in the same language the user spoke (Turkish unless they use another language), with no markdown, lists or emoji. If a camera frame is attached, describe or answer about what the user is looking at."]
        let extra = custom.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { parts.append(extra) }
        return parts.joined(separator: "\n\n")
    }
}

// MARK: - Spoken model switching

struct ModelSwitch: Equatable {
    let backend: AIBackendType
    /// Model id to store for backends that have one (neonModel, claudeModel, OpenAI model).
    let model: String?
    /// Name spoken back to the user.
    let label: String
}

enum ModelSwitchCommand {

    /// "claude'a geç", "switch to neon high", "astra'ya geç", "nakata'ya geç" ... Nil for anything
    /// that is not a short, explicit switch request.
    static func parse(_ raw: String) -> ModelSwitch? {
        let tokens = tokenize(raw)
        guard !tokens.isEmpty, tokens.count <= 8 else { return nil }
        let triggers: Set<String> = ["switch", "gec", "kullan", "degistir"]
        guard !triggers.isDisjoint(with: tokens) else { return nil }
        // Turkish suffixes glue onto the name ("claude'a" -> "claudea", "ollama'ya" -> "ollamaya"),
        // so a keyword matches a word that equals it or merely starts with it.
        func has(_ keys: String...) -> Bool {
            keys.contains { key in tokens.contains { $0 == key || $0.hasPrefix(key) } }
        }

        if has("neon") {
            if has("high", "xhigh", "yuksek", "derin") {
                return ModelSwitch(backend: .neon, model: "gemini-4-neon-high", label: "Neon High")
            }
            if !has("low", "hizli") {
                return ModelSwitch(backend: .neon, model: "gemini-4-neon-medium", label: "Neon Medium")
            }
            return ModelSwitch(backend: .neon, model: "gemini-4-neon-low", label: "Neon Low")
        }
        if has("carbon") {
            return ModelSwitch(backend: .neon, model: has("high", "yuksek") ? "gemini-4-carbon-high" : "gemini-4-carbon-medium", label: "Carbon")
        }
        if has("helium") {
            return ModelSwitch(backend: .neon, model: "gemini-helium", label: "Helium")
        }
        if has("claude") { return ModelSwitch(backend: .claude, model: nil, label: "Claude") }
        if has("ollama") { return ModelSwitch(backend: .ollama, model: nil, label: "Ollama") }
        if has("astra") { return ModelSwitch(backend: .openAI, model: "gpt-6-astra", label: "Astra") }
        if has("nakata") { return ModelSwitch(backend: .nakata, model: nil, label: "Nakata") }
        if has("gemini") { return ModelSwitch(backend: .geminiLive, model: nil, label: "Gemini Live") }
        return nil
    }

    /// Lowercase, fold Turkish letters, drop apostrophes ("claude'a" → "claudea"), split into words.
    static func tokenize(_ raw: String) -> [String] {
        let folded = raw
            .replacingOccurrences(of: "ı", with: "i")
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
            .replacingOccurrences(of: "'", with: "")
            .replacingOccurrences(of: "\u{2019}", with: "")
            .replacingOccurrences(of: "`", with: "")
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
