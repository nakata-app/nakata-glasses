// OpenVision - GlassesButtonService.swift
// Turns the Ray-Ban Meta temple touchpad (and AirPods / any Bluetooth headset button) into a
// hands-free "Nakata" trigger without Siri or a spoken wake word.
//
// The glasses send standard AVRCP media-remote events over Bluetooth (single tap = play/pause,
// double tap = next, triple tap = previous). iOS routes those to whichever app is the active
// "Now Playing" app, so we keep a silent looping track alive and claim the remote commands.
// Long-press on the touchpad and the capture button are reserved by Meta and are not exposed.

import AVFoundation
import MediaPlayer
import UIKit

@MainActor
final class GlassesButtonService {

    static let shared = GlassesButtonService()

    private var player: AVAudioPlayer?
    private var onTrigger: (() -> Void)?
    private var lastTrigger = Date.distantPast
    private var isConfigured = false
    private let debounce: TimeInterval = 1.0

    private init() {}

    /// Registers the trigger. Safe to call repeatedly; the latest handler wins.
    func start(onTrigger: @escaping () -> Void) {
        self.onTrigger = onTrigger
        guard !isConfigured else { return }
        isConfigured = true

        let center = MPRemoteCommandCenter.shared()
        let primaryCommands: [MPRemoteCommand] = [
            center.togglePlayPauseCommand,
            center.playCommand,
            center.pauseCommand
        ]
        for command in primaryCommands {
            command.isEnabled = true
            command.addTarget { [weak self] _ in
                Task { @MainActor in self?.firePrimary() }
                return .success
            }
        }

        // Double tap on Ray-Ban temple sends AVRCP nextTrack: pause/resume background music if active,
        // otherwise wake/toggle Nakata Live.
        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.fireSecondary(isTripleTap: false) }
            return .success
        }

        // Triple tap sends AVRCP previousTrack: stop background music if active, otherwise wake Nakata.
        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.fireSecondary(isTripleTap: true) }
            return .success
        }

        startSilentPlayer()
        publishNowPlaying()
        registerLifecycleObservers()
    }

    private func registerLifecycleObservers() {
        let nc = NotificationCenter.default
        nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshNowPlaying() }
        }
        nc.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.refreshNowPlaying() }
        }
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let rawType = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            guard AVAudioSession.InterruptionType(rawValue: rawType) == .ended else { return }
            Task { @MainActor in self?.refreshNowPlaying() }
        }
    }

    func refreshNowPlaying() {
        if player == nil {
            startSilentPlayer()
        } else if player?.isPlaying == false {
            player?.play()
        }
        publishNowPlaying()
    }

    private func firePrimary() {
        let now = Date()
        guard now.timeIntervalSince(lastTrigger) >= debounce else { return }
        lastTrigger = now
        print("[GlassesButton] single tap → Nakata trigger")
        onTrigger?()
        if player?.isPlaying == false { player?.play() }
        publishNowPlaying()
    }

    private func fireSecondary(isTripleTap: Bool) {
        let now = Date()
        guard now.timeIntervalSince(lastTrigger) >= 0.5 else { return }
        lastTrigger = now
        if GlassesMediaPlayer.shared.hasActiveTrack {
            if isTripleTap {
                _ = GlassesMediaPlayer.shared.stop()
            } else {
                _ = GlassesMediaPlayer.shared.togglePlayPause()
            }
            if player?.isPlaying == false { player?.play() }
            return
        }
        onTrigger?()
        if player?.isPlaying == false { player?.play() }
        publishNowPlaying()
    }

    private func startSilentPlayer() {
        guard player == nil, let data = Self.silentWAV(seconds: 1) else { return }
        do {
            let p = try AVAudioPlayer(data: data)
            p.numberOfLoops = -1
            p.volume = 0
            p.prepareToPlay()
            p.play()
            player = p
        } catch {
            print("[GlassesButton] silent player failed: \(error.localizedDescription)")
        }
    }

    private func publishNowPlaying() {
        guard !GlassesMediaPlayer.shared.hasActiveTrack else { return }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: "Nakata Glasses",
            MPMediaItemPropertyArtist: "Dokun → konuş",
            MPNowPlayingInfoPropertyPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: 0
        ]
        MPNowPlayingInfoCenter.default().playbackState = .playing
    }

    /// 8 kHz mono 16-bit PCM silence wrapped in a WAV header.
    private static func silentWAV(seconds: Int) -> Data? {
        let sampleRate = 8000
        let byteCount = sampleRate * seconds * 2
        var data = Data()
        func put32(_ v: UInt32) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 4)) }
        func put16(_ v: UInt16) { var x = v.littleEndian; data.append(Data(bytes: &x, count: 2)) }
        data.append("RIFF".data(using: .ascii)!)
        put32(UInt32(36 + byteCount))
        data.append("WAVE".data(using: .ascii)!)
        data.append("fmt ".data(using: .ascii)!)
        put32(16); put16(1); put16(1)
        put32(UInt32(sampleRate)); put32(UInt32(sampleRate * 2))
        put16(2); put16(16)
        data.append("data".data(using: .ascii)!)
        put32(UInt32(byteCount))
        data.append(Data(count: byteCount))
        return data
    }
}
