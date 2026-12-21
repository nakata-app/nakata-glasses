// OpenVision - PhoneControlTool.swift
// Direct iPhone control from voice: deep-linking apps (WhatsApp, Instagram, Spotify, YouTube,
// Maps, Phone, SMS, Shortcuts), controlling iPhone system music playback, and checking iPhone battery.

import Foundation
import MediaPlayer
import UIKit

struct PhoneControlTool: NativeTool {
    let name = "phone_control"
    let description = """
    Control the user's iPhone directly: open or deep-link iPhone apps ('whatsapp', 'instagram', 'instagram_dm', 'spotify', 'youtube', 'maps', 'call', 'sms', 'shortcut', 'url'), \
    control iPhone Apple Music / system media player ('music_play', 'music_pause', 'music_next', 'music_prev'), or check 'battery' level. \
    Note: when the iPhone is locked in a pocket and the user wants hands-free music in the glasses, prefer 'glasses_media' (youtube_play) or 'nakata_mac' (spotify_play); when the user wants WhatsApp/iMessage read or sent hands-free while locked, prefer 'nakata_mac' (nakata_agent or imessage_send).
    """

    var parametersSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": [
                        "whatsapp", "instagram", "instagram_dm", "spotify", "youtube", "maps",
                        "call", "sms", "shortcut", "url",
                        "music_play", "music_pause", "music_next", "music_prev", "battery"
                    ],
                    "description": "iPhone action to execute."
                ],
                "target": [
                    "type": "string",
                    "description": "Phone number, username, Shortcut name, search query, address, or full URL."
                ],
                "text": [
                    "type": "string",
                    "description": "Optional pre-filled message text for whatsapp or sms."
                ]
            ],
            "required": ["action"]
        ]
    }

    func execute(args: [String: Any]) async throws -> String {
        let action = (args["action"] as? String) ?? "battery"
        let target = ((args["target"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let text = ((args["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        switch action {
        case "battery":
            return await MainActor.run {
                UIDevice.current.isBatteryMonitoringEnabled = true
                let level = UIDevice.current.batteryLevel
                let pct = level >= 0 ? Int((level * 100).rounded()) : -1
                let state: String = {
                    switch UIDevice.current.batteryState {
                    case .charging: return "şarj oluyor"
                    case .full: return "tam dolu"
                    default: return "pilde"
                    }
                }()
                return pct >= 0 ? "iPhone şarjı yüzde \(pct) (\(state))." : "Pil seviyesi okunamadı."
            }

        case "music_play":
            MPMusicPlayerController.systemMusicPlayer.play()
            return "iPhone müzik çalar başlatıldı."
        case "music_pause":
            MPMusicPlayerController.systemMusicPlayer.pause()
            return "iPhone müzik çalar duraklatıldı."
        case "music_next":
            MPMusicPlayerController.systemMusicPlayer.skipToNextItem()
            return "iPhone'da sıradaki şarkıya geçildi."
        case "music_prev":
            MPMusicPlayerController.systemMusicPlayer.skipToPreviousItem()
            return "iPhone'da önceki şarkıya dönüldü."

        default:
            guard let url = buildDeepLink(action: action, target: target, text: text) else {
                return "Geçerli bir uygulama bağlantısı oluşturulamadı."
            }
            let opened = await Self.openURL(url)
            if opened {
                return "iPhone'da \(action) açıldı."
            } else {
                return "iPhone kilitli olduğu veya uygulama yüklü olmadığı için ekran açılamadı; kilitliyken mesaj/işlem için Mac köprüsünü kullanıyorum."
            }
        }
    }

    @MainActor
    private static func openURL(_ url: URL) async -> Bool {
        await withCheckedContinuation { cont in
            UIApplication.shared.open(url, options: [:]) { ok in
                cont.resume(returning: ok)
            }
        }
    }

    private func buildDeepLink(action: String, target: String, text: String) -> URL? {
        let encTarget = target.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        let encText = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""

        switch action {
        case "whatsapp":
            if !target.isEmpty || !text.isEmpty {
                let phone = target.filter { $0.isNumber || $0 == "+" }
                var q = [String]()
                if !phone.isEmpty { q.append("phone=\(phone)") }
                if !encText.isEmpty { q.append("text=\(encText)") }
                return URL(string: "whatsapp://send?" + q.joined(separator: "&"))
            }
            return URL(string: "whatsapp://app")
        case "instagram":
            if !target.isEmpty {
                let clean = target.replacingOccurrences(of: "@", with: "")
                return URL(string: "instagram://user?username=\(clean)")
            }
            return URL(string: "instagram://app")
        case "instagram_dm":
            return URL(string: "instagram://direct-inbox")
        case "spotify":
            return target.isEmpty ? URL(string: "spotify:") : URL(string: "spotify:search:\(encTarget)")
        case "youtube":
            return target.isEmpty
                ? URL(string: "youtube://")
                : URL(string: "youtube://results?search_query=\(encTarget)")
        case "maps":
            return URL(string: "maps://?q=\(encTarget)")
        case "call":
            let digits = target.filter { $0.isNumber || $0 == "+" }
            return digits.isEmpty ? nil : URL(string: "tel://\(digits)")
        case "sms":
            let digits = target.filter { $0.isNumber || $0 == "+" }
            return URL(string: "sms:\(digits)&body=\(encText)")
        case "shortcut":
            return URL(string: "shortcuts://run-shortcut?name=\(encTarget)")
        case "url":
            return URL(string: target.hasPrefix("http") ? target : "https://\(target)")
        default:
            return nil
        }
    }
}
