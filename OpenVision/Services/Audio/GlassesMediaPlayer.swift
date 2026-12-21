// OpenVision - GlassesMediaPlayer.swift
// Streams ad-free YouTube audio (proxied via Mac mini :8788/v1/media/youtube) directly into the
// Ray-Ban glasses in the background — works even while the iPhone screen is locked in a pocket.
// Automatically ducks volume while Nakata is listening or speaking.

import AVFoundation
import Foundation
import MediaPlayer

@MainActor
final class GlassesMediaPlayer: ObservableObject {
    static let shared = GlassesMediaPlayer()

    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var currentTitle: String?

    var hasActiveTrack: Bool {
        player != nil && currentTitle != nil
    }

    private var player: AVPlayer?
    private var endObserver: NSObjectProtocol?
    private var normalVolume: Float = 0.85
    private var isDucked: Bool = false

    private init() {}

    func playYouTube(query: String) async throws -> String {
        let settings = SettingsManager.shared.settings
        let roots = await MacBridgeResolver.shared.orderedRoots(preferred: settings.neonBridgeURL)
        let token = settings.neonAuthToken.trimmingCharacters(in: .whitespacesAndNewlines)

        for root in roots {
            var comps = URLComponents(url: root.appendingPathComponent("v1/media/youtube"), resolvingAgainstBaseURL: false)
            comps?.queryItems = [URLQueryItem(name: "q", value: query)]
            guard let resolveURL = comps?.url else { continue }

            var req = URLRequest(url: resolveURL)
            req.timeoutInterval = 20
            if !token.isEmpty {
                req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            }

            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let streamPath = json["streamPath"] as? String else { continue }
                let title = (json["title"] as? String) ?? query
                let cleanPath = streamPath.hasPrefix("/") ? String(streamPath.dropFirst()) : streamPath
                let streamURL = root.appendingPathComponent(cleanPath)
                startStream(url: streamURL, title: title)
                return "Çalıyor: \(title)"
            } catch {
                continue
            }
        }
        throw NSError(
            domain: "GlassesMediaPlayer",
            code: -1,
            userInfo: [NSLocalizedDescriptionKey: "YouTube ses köprüsüne ulaşılamadı (Mac mini Wi-Fi veya Tailscale açık olmalı)."]
        )
    }

    private func startStream(url: URL, title: String) {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        player?.pause()
        let item = AVPlayerItem(url: url)
        let av = AVPlayer(playerItem: item)
        av.automaticallyWaitsToMinimizeStalling = true
        av.volume = isDucked ? min(normalVolume, 0.18) : normalVolume

        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.player = nil
                self?.currentTitle = nil
                self?.isPlaying = false
                GlassesButtonService.shared.refreshNowPlaying()
            }
        }

        player = av
        currentTitle = title
        isPlaying = true
        av.play()
        updateNowPlaying(playing: true)
    }

    func togglePlayPause() -> String {
        isPlaying ? pause() : resume()
    }

    func pause() -> String {
        guard let player else { return "Şu an çalan bir medya yok." }
        player.pause()
        isPlaying = false
        updateNowPlaying(playing: false)
        return "Müzik duraklatıldı."
    }

    func resume() -> String {
        guard let player else { return "Devam ettirilecek bir parça yok." }
        player.volume = isDucked ? min(normalVolume, 0.18) : normalVolume
        player.play()
        isPlaying = true
        updateNowPlaying(playing: true)
        return currentTitle.map { "Devam ediyor: \($0)" } ?? "Müzik devam ediyor."
    }

    func stop() -> String {
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
        player?.pause()
        player = nil
        isPlaying = false
        let old = currentTitle
        currentTitle = nil
        GlassesButtonService.shared.refreshNowPlaying()
        return old != nil ? "Müzik kapatıldı." : "Şu an çalan bir medya yok."
    }

    private func updateNowPlaying(playing: Bool) {
        guard let title = currentTitle else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: "Nakata Glasses · Çift dokun duraklat",
            MPNowPlayingInfoPropertyPlaybackRate: playing ? 1.0 : 0.0
        ]
        MPNowPlayingInfoCenter.default().playbackState = playing ? .playing : .paused
    }

    func setVolume(percent: Int) -> String {
        let clamped = max(0, min(100, percent))
        normalVolume = Float(clamped) / 100.0
        player?.volume = isDucked ? min(normalVolume, 0.18) : normalVolume
        return "Müzik sesi yüzde \(clamped) yapıldı."
    }

    func setDucked(_ ducked: Bool) {
        isDucked = ducked
        guard let player else { return }
        player.volume = ducked ? min(normalVolume, 0.18) : normalVolume
    }
}
