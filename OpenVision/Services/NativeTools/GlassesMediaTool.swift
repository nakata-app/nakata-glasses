// OpenVision - GlassesMediaTool.swift
// Plays YouTube music/podcasts directly into the Ray-Ban glasses in the background (even when the
// iPhone screen is locked) via GlassesMediaPlayer.

import Foundation

struct GlassesMediaTool: NativeTool {
    let name = "glasses_media"
    let description = """
    Play YouTube music, songs, or podcasts directly into the user's Ray-Ban glasses in the background (works even while the iPhone screen is locked), or pause/resume/stop/adjust media volume. \
    Use this whenever the user says 'müzik aç', 'YouTube'dan ... aç/çal', 'şarkıyı durdur', 'devam et', or 'müzik sesini kıs/aç'.
    """

    var parametersSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "action": [
                    "type": "string",
                    "enum": ["youtube_play", "pause", "resume", "stop", "volume", "status"],
                    "description": "Media action to perform."
                ],
                "query": [
                    "type": "string",
                    "description": "Song, artist, or video query when action is youtube_play."
                ],
                "volume_percent": [
                    "type": "integer",
                    "description": "Volume 0-100 when action is volume."
                ]
            ],
            "required": ["action"]
        ]
    }

    func execute(args: [String: Any]) async throws -> String {
        let action = (args["action"] as? String) ?? "status"
        switch action {
        case "youtube_play":
            let q = ((args["query"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !q.isEmpty else { return "Çalınacak şarkı veya sanatçı adını söyle." }
            return try await GlassesMediaPlayer.shared.playYouTube(query: q)
        case "pause":
            return await MainActor.run { GlassesMediaPlayer.shared.pause() }
        case "resume":
            return await MainActor.run { GlassesMediaPlayer.shared.resume() }
        case "stop":
            return await MainActor.run { GlassesMediaPlayer.shared.stop() }
        case "volume":
            let lvl = (args["volume_percent"] as? Int) ?? 70
            return await MainActor.run { GlassesMediaPlayer.shared.setVolume(percent: lvl) }
        default:
            return await MainActor.run {
                if GlassesMediaPlayer.shared.isPlaying, let t = GlassesMediaPlayer.shared.currentTitle {
                    return "Şu an gözlükte çalıyor: \(t)"
                }
                return "Şu an gözlükte çalan bir parça yok."
            }
        }
    }
}
