// OpenVision - NakataMacTool.swift
// Hands-free Mac mini / PC & app controller over LAN or Tailscale (:8788/v1/mac/task).
// Controls Spotify, Mac system volume/apps/URLs, and delegates complex WhatsApp, iMessage,
// browser/CUA, repo, or computer-use tasks to the full Nakata Gateway (:8787) on Mac mini.

import Foundation

struct NakataMacTool: NativeTool {
    let name = "nakata_mac"
    let description = """
    Control the user's paired Mac mini / computer and connected apps (Spotify, WhatsApp, iMessage, browser, terminal, Mac apps, system volume) over LAN/Tailscale. \
    Actions: \
    'spotify_play' (optional 'query' song/artist to search and play, or empty to resume), \
    'spotify_pause', 'spotify_next', 'spotify_prev', 'spotify_status', \
    'mac_volume' ('value': '0'-'100', '+15', '-15', or 'mute'), \
    'mac_open' ('target': app name like 'Spotify'/'WhatsApp'/'Safari' or a full https:// URL, e.g. YouTube), \
    'imessage_send' ('target': phone/email/handle, 'task': message body), \
    'nakata_agent' ('task': full natural-language instruction for Nakata on the Mac — e.g. reading/sending WhatsApp or Instagram DMs, controlling iPhone Mirroring or Mac screen via CUA, checking servers/repos, running commands).
    """

    var parametersSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": [
                        "spotify_play", "spotify_pause", "spotify_next", "spotify_prev", "spotify_status",
                        "mac_volume", "mac_open", "imessage_send", "nakata_agent"
                    ],
                    "description": "Which Mac / app action to run."
                ],
                "query": [
                    "type": "string",
                    "description": "Song, artist, or playlist name when action is spotify_play."
                ],
                "target": [
                    "type": "string",
                    "description": "App name or URL when action is mac_open."
                ],
                "value": [
                    "type": "string",
                    "description": "Volume level (0-100, +15, -15, mute) when action is mac_volume."
                ],
                "task": [
                    "type": "string",
                    "description": "Full natural-language task for the Mac Nakata agent when action is nakata_agent."
                ]
            ],
            "required": ["action"]
        ]
    }

    func execute(args: [String: Any]) async throws -> String {
        let action = (args["action"] as? String) ?? "nakata_agent"
        let (bridgeURL, token) = await MainActor.run {
            let s = SettingsManager.shared.settings
            return (s.neonBridgeURL, s.neonAuthToken)
        }
        let candidates = [bridgeURL, "http://192.168.0.14:8788", "http://100.84.4.35:8788"]
        let timeout: TimeInterval = (action == "nakata_agent") ? 75.0 : 8.0

        var seen = Set<String>()
        for raw in candidates {
            guard let root = BackendURL.root(from: raw), seen.insert(root.absoluteString).inserted else { continue }
            var req = URLRequest(url: root.appendingPathComponent("v1/mac/task"))
            req.httpMethod = "POST"
            req.timeoutInterval = timeout
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            let trimmed = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                req.setValue("Bearer \(trimmed)", forHTTPHeaderField: "Authorization")
            }
            req.httpBody = try JSONSerialization.data(withJSONObject: args)
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                if (200...299).contains(code),
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let result = json["result"] as? String, !result.isEmpty {
                    return result
                }
                if code >= 400,
                   let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let err = (json["error"] as? [String: Any])?["message"] as? String {
                    return "Mac bridge error: \(err)"
                }
            } catch {
                continue
            }
        }
        return "Mac mini'ye şu an ulaşılamadı (Wi-Fi veya Tailscale bağlantısını kontrol et)."
    }
}
