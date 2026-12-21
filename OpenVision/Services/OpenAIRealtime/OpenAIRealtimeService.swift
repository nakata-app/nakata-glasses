// OpenVision - OpenAIRealtimeService.swift
// Decoupled Realtime Voice I/O + Frontier Brain service for Nakata Glasses.
//
// Why decoupled:
// Monolithic speech-to-speech realtime models (`gpt-realtime-*`) have great 24 kHz vocal cords
// (`marin`) and instant server-VAD barge-in, but shallow reasoning that babbles in Turkish and
// cannot reliably orchestrate Mac/PC + phone tools.
//
// Here we set `turn_detection.create_response = false` so the Realtime socket NEVER invents its own
// answers:
//   1. Ear: 24 kHz PCM16 upload + `near_field` Bluetooth mic noise reduction + `gpt-4o-transcribe`
//      pinned to the user's language (`tr`/`en`) + server-VAD barge-in (`interrupt_response: true`).
//   2. Brain: Every completed user transcript (+ latest camera frame) goes to the user's real
//      Frontier Brain (`gpt-6.3-astra` with `reasoning_effort: low` + `nakata_mac` PC/Spotify/
//      WhatsApp/iMessage control + iPhone tools + `web_search`, or OAuth ChatGPT Subscription /
//      OAuth Gemini 4 Neon / Claude / Nakata Gateway).
//   3. Mouth: The clean answer is spoken verbatim via `response.create` with `conversation: "none"`
//      on cheap `gpt-realtime-2.1-mini` (`marin` voice) — zero history token accumulation and zero
//      dumb realtime babble.

import Foundation
import AVFoundation

/// Backend-agnostic surface for the live audio + video mode. GeminiLiveService and
/// OpenAIRealtimeService both conform, so the view layer can pick one at runtime.
@MainActor
protocol LiveVideoService: AnyObject {
    var onAudioReceived: ((Data) -> Void)? { get set }
    var onInputTranscription: ((String, Bool) -> Void)? { get set }
    var onOutputTranscription: ((String) -> Void)? { get set }
    var onTurnComplete: (() -> Void)? { get set }
    var onDisconnected: (() -> Void)? { get set }
    var onInterrupted: (() -> Void)? { get set }

    /// Sample rate (Hz) this backend expects for uploaded mic audio (PCM16 mono).
    var inputSampleRate: Int { get }
    /// Sample rate (Hz) of the audio this backend returns (PCM16 mono).
    var outputSampleRate: Int { get }

    func connect() async throws
    func disconnect() async
    func reconnect() async throws
    func sendAudio(data: Data)
    func sendVideoFrame(imageData: Data)
}

extension LiveVideoService {
    var onInterrupted: (() -> Void)? {
        get { nil }
        set {}
    }
}

@MainActor
final class OpenAIRealtimeService: ObservableObject, LiveVideoService {
    // MARK: - Singleton

    static let shared = OpenAIRealtimeService()

    // MARK: - Published State

    @Published var connectionState: AIConnectionState = .disconnected
    @Published var isProcessing: Bool = false
    @Published var isModelSpeaking: Bool = false
    @Published var lastError: String?

    // MARK: - Configuration

    private var settings: AppSettings { SettingsManager.shared.settings }
    private var apiKey: String { settings.openAIAPIKey }

    private var videoFPS: Int {
        max(1, settings.geminiVideoFPS)
    }

    let inputSampleRate = Constants.OpenAIRealtime.inputSampleRate
    let outputSampleRate = Constants.OpenAIRealtime.outputSampleRate

    // MARK: - Callbacks

    var onAudioReceived: ((Data) -> Void)?
    var onInputTranscription: ((String, Bool) -> Void)?
    var onOutputTranscription: ((String) -> Void)?
    var onTurnComplete: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onInterrupted: (() -> Void)?
    var onConnectionStateChanged: ((AIConnectionState) -> Void)?

    // MARK: - WebSocket & Frontier Brain State

    private var webSocket: URLSessionWebSocketTask?
    private var urlSession: URLSession?
    private var receiveTask: Task<Void, Never>?
    private var brainTask: Task<Void, Never>?
    private var idleWatchdogTask: Task<Void, Never>?
    private var lastActivityAt: Date = Date()
    /// Auto-closes the paid Realtime audio stream after 45s of total silence so pocket/idle time costs $0.00.
    private let idleAutoSleepSeconds: TimeInterval = 45
    private var brainTurnGeneration: Int = 0
    private var isSpeakingProgressCue: Bool = false
    private var isSessionReady: Bool = false
    private var inputTranscriptionDeltas: [String: String] = [:]
    /// Circuit-breaker: if the OpenAI key only has Realtime voice budget (401/403/429/quota on Chat),
    /// route subsequent voice turns straight to $0 OAuth Gemini Neon (with full tool-calling) in 0ms.
    private var openAIChatCircuitBrokenForKey: String?

    // MARK: - Video Frame Cache (passed directly to Frontier Brain)

    private var lastFrameTime: Date = .distantPast
    private var latestVideoFrame: Data?
    private var latestVideoFrameAt: Date = .distantPast
    private var frameInterval: TimeInterval { 1.0 / Double(videoFPS) }

    // MARK: - Initialization

    private init() {}

    nonisolated static func mergeInputTranscription(_ current: String, with delta: String) -> String {
        current + delta
    }

    // MARK: - Connection

    func connect() async throws {
        guard !apiKey.isEmpty else { throw AIBackendError.notConfigured }
        guard !connectionState.isUsable, !connectionState.isAttempting else { return }

        connectionState = .connecting
        onConnectionStateChanged?(connectionState)

        do {
            guard let url = buildWebSocketURL() else { throw AIBackendError.connectionFailed }

            var request = URLRequest(url: url)
            request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            request.timeoutInterval = 30

            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 30
            urlSession = URLSession(configuration: config)
            webSocket = urlSession?.webSocketTask(with: request)
            webSocket?.resume()

            startReceiving()

            var running = false
            for _ in 0..<15 {
                if webSocket?.state == .running { running = true; break }
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            guard running else { throw AIBackendError.connectionTimeout }

            for _ in 0..<50 {
                if isSessionReady { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard isSessionReady else { throw AIBackendError.connectionFailed }

            connectionState = .connected
            lastActivityAt = Date()
            startIdleWatchdog()
            onConnectionStateChanged?(connectionState)
            print("[OpenAIRealtime] Connected (Decoupled Vocal-Cord + Frontier Brain mode)")

        } catch {
            lastError = error.localizedDescription
            connectionState = .failed(error.localizedDescription)
            onConnectionStateChanged?(connectionState)
            closeWebSocket()
            throw error
        }
    }

    func disconnect() async {
        guard connectionState != .disconnected else { return }
        print("[OpenAIRealtime] Disconnecting")
        connectionState = .disconnected
        onConnectionStateChanged?(connectionState)
        closeWebSocket()
        onDisconnected?()
    }

    func reconnect() async throws {
        connectionState = .disconnected
        onConnectionStateChanged?(connectionState)
        closeWebSocket()
        try await connect()
    }

    private func buildWebSocketURL() -> URL? {
        var base = settings.openAIBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base = String(base.dropLast()) }
        if base.hasPrefix("https://") {
            base = "wss://" + base.dropFirst("https://".count)
        } else if base.hasPrefix("http://") {
            base = "ws://" + base.dropFirst("http://".count)
        }
        let model = settings.openAIRealtimeModel.isEmpty
            ? Constants.OpenAIRealtime.modelName : settings.openAIRealtimeModel
        var components = URLComponents(string: base + Constants.OpenAIRealtime.websocketPath)
        components?.queryItems = [URLQueryItem(name: "model", value: model)]
        return components?.url
    }

    private func closeWebSocket() {
        idleWatchdogTask?.cancel()
        idleWatchdogTask = nil
        brainTask?.cancel()
        brainTask = nil
        GlassesMediaPlayer.shared.setDucked(false)
        receiveTask?.cancel()
        receiveTask = nil
        webSocket?.cancel(with: .normalClosure, reason: nil)
        webSocket = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        isSessionReady = false
        isModelSpeaking = false
        isSpeakingProgressCue = false
        isProcessing = false
        latestVideoFrame = nil
        inputTranscriptionDeltas.removeAll()
    }

    // MARK: - Session setup (Gagged Vocal-Cord + Turkish Ear)

    private func sendSessionUpdate() async throws {
        let voice = settings.openAIRealtimeVoice.isEmpty
            ? Constants.OpenAIRealtime.voice : settings.openAIRealtimeVoice
        let lang = SpeechLanguageStore.shared.languageCodePrefix
        var transcription: [String: Any] = [
            "model": "gpt-4o-transcribe"
        ]
        if lang == "tr" || lang == "en" {
            transcription["language"] = lang
        }
        if lang == "tr" {
            transcription["prompt"] = "Türkçe konuşma. Özel isimler: Nakata, Atakan, Ray-Ban, Mac, Spotify, WhatsApp, Instagram, YouTube, Tailscale."
        }

        let session: [String: Any] = [
            "type": "session.update",
            "session": [
                "type": "realtime",
                "instructions": "You are a precision voice synthesizer. Read ONLY the exact text provided in each response's instructions word-for-word with natural Turkish prosody, adding zero extra words, commentary, or greetings.",
                "output_modalities": ["audio"],
                "audio": [
                    "input": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": inputSampleRate
                        ],
                        "noise_reduction": [
                            "type": "near_field"
                        ],
                        "turn_detection": [
                            "type": "server_vad",
                            "threshold": 0.55,
                            "prefix_padding_ms": 300,
                            "silence_duration_ms": 550,
                            "create_response": false,
                            "interrupt_response": true
                        ],
                        "transcription": transcription
                    ],
                    "output": [
                        "format": [
                            "type": "audio/pcm",
                            "rate": outputSampleRate
                        ],
                        "voice": voice
                    ]
                ]
            ]
        ]
        try await sendJSON(session)
    }

    // MARK: - Send Audio & Video

    func sendAudio(data: Data) {
        let allowFullDuplex = AudioSessionManager.shared.isBluetoothHFPActive
        guard connectionState.isUsable, (!isModelSpeaking || allowFullDuplex) else { return }

        let message: [String: Any] = [
            "type": "input_audio_buffer.append",
            "audio": data.base64EncodedString()
        ]
        Task { try? await sendJSON(message) }
    }

    func sendVideoFrame(imageData: Data) {
        guard connectionState.isUsable else { return }
        let now = Date()
        guard now.timeIntervalSince(lastFrameTime) >= frameInterval else { return }
        lastFrameTime = now
        // Cache locally for the Frontier Brain rather than inflating Realtime WebSocket tokens.
        latestVideoFrame = imageData
        latestVideoFrameAt = now
    }

    // MARK: - Frontier Brain Delegation & Verbatim Speech

    /// Dispatches a text command captured during a one-breath wake phrase ("Nakata Daft Punk aç")
    /// as soon as the Realtime WebSocket session is ready to synthesize the spoken reply.
    func submitTextTurn(_ rawText: String) {
        let cleaned = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        Task { @MainActor [weak self] in
            for _ in 0..<30 {
                guard let self else { return }
                if self.connectionState.isUsable && self.isSessionReady {
                    self.lastActivityAt = Date()
                    self.onInputTranscription?(cleaned, true)
                    self.handleCompletedUserTranscript(cleaned)
                    return
                }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func handleCompletedUserTranscript(_ rawTranscript: String) {
        let cleaned = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let letterCount = cleaned.unicodeScalars.filter { CharacterSet.letters.contains($0) }.count
        guard letterCount >= 2 else { return }

        // Stop words spoken alone just halt speech without querying the brain.
        let lower = cleaned.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if ["dur", "sus", "bekle", "iptal", "stop"].contains(lower) {
            cancelActiveTurn()
            return
        }

        brainTask?.cancel()
        brainTurnGeneration += 1
        let turnGen = brainTurnGeneration
        isProcessing = true

        // Attach camera frame only if captured recently (within last 15s of streaming).
        let frame: Data? = (Date().timeIntervalSince(latestVideoFrameAt) <= 15) ? latestVideoFrame : nil

        brainTask = Task { @MainActor [weak self] in
            guard let self else { return }

            // Subtle cue if a Mac / WhatsApp / Spotify / web tool takes > 2.2s.
            let cueTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_200_000_000)
                guard let self, !Task.isCancelled, self.brainTurnGeneration == turnGen, !self.isModelSpeaking else { return }
                self.isSpeakingProgressCue = true
                try? await self.speakVerbatim("Bakıyorum.", updateTranscript: false)
            }

            let reply = await self.queryFrontierBrain(transcript: cleaned, imageData: frame)
            cueTask.cancel()

            guard !Task.isCancelled, self.brainTurnGeneration == turnGen, self.connectionState.isUsable else { return }
            let spoken = Self.cleanForVerbatimSpeech(reply)
            guard !spoken.isEmpty else {
                self.isProcessing = false
                return
            }

            if self.isSpeakingProgressCue {
                self.isSpeakingProgressCue = false
                self.onInterrupted?()
                try? await self.sendJSON(["type": "response.cancel"])
            }

            do {
                try await self.speakVerbatim(spoken, updateTranscript: true)
            } catch {
                print("[OpenAIRealtime] speakVerbatim failed: \(error)")
                self.isProcessing = false
            }
        }
    }

    private func queryFrontierBrain(transcript: String, imageData: Data?) async -> String {
        switch settings.aiBackend {
        case .neon:
            if let r = try? await queryNeonWithCandidates(transcript, imageData: imageData) { return r }
        case .nakata:
            if settings.isNakataConfigured,
               let r = try? await NakataService.shared.generateReply(transcript, imageData: imageData) {
                return r
            }
        case .claude:
            if settings.isClaudeConfigured,
               let r = try? await ClaudeService.shared.generateReply(transcript, imageData: imageData) {
                return r
            }
        default:
            break
        }

        // Primary Frontier Brain: GPT-6.3-Astra (reasoning_effort: low) + NakataMacTool + WebSearch + iPhone tools.
        // If this OpenAI key is Realtime-only / out of Chat quota, skip straight to $0 OAuth Neon (with full tools).
        if openAIChatCircuitBrokenForKey == apiKey {
            if let neonReply = try? await queryNeonWithCandidates(transcript, imageData: imageData) {
                return neonReply
            }
        }

        do {
            return try await OpenAIService.shared.generateReply(transcript, imageData: imageData)
        } catch {
            let errLower = error.localizedDescription.lowercased()
            if ["quota", "429", "401", "403", "insufficient", "billing", "access", "not found", "model_not_found"]
                .contains(where: { errLower.contains($0) }) {
                print("[OpenAIRealtime] OpenAI Chat circuit-breaker tripped → routing straight to $0 Neon OAuth with tools")
                openAIChatCircuitBrokenForKey = apiKey
            } else {
                print("[OpenAIRealtime] OpenAI brain error (\(error.localizedDescription)) — trying Mac Neon OAuth fallback")
            }
            if let fallback = try? await queryNeonWithCandidates(transcript, imageData: imageData) {
                return fallback
            }
            return "Bağlantıda geçici bir sorun oluştu, tekrar söyler misin?"
        }
    }

    private func queryNeonWithCandidates(_ text: String, imageData: Data?) async throws -> String {
        let roots = await MacBridgeResolver.shared.orderedRoots(preferred: settings.neonBridgeURL)
        var lastError: Error = BackendError.notConfigured("Gemini Neon")
        for root in roots {
            do {
                return try await NeonService.shared.generateReply(text, imageData: imageData, overrideBaseURL: root.absoluteString)
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func startIdleWatchdog() {
        idleWatchdogTask?.cancel()
        idleWatchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                guard let self, self.connectionState.isUsable else { break }
                if self.isProcessing || self.isModelSpeaking {
                    self.lastActivityAt = Date()
                    continue
                }
                if Date().timeIntervalSince(self.lastActivityAt) >= self.idleAutoSleepSeconds {
                    print("[OpenAIRealtime] 45s idle silence — auto-sleeping Realtime socket ($0 standby)")
                    await self.disconnect()
                    break
                }
            }
        }
    }

    private func speakVerbatim(_ text: String, updateTranscript: Bool) async throws {
        lastActivityAt = Date()
        GlassesMediaPlayer.shared.setDucked(true)
        if updateTranscript {
            onOutputTranscription?(text)
        }
        let payload: [String: Any] = [
            "type": "response.create",
            "response": [
                "conversation": "none",
                "output_modalities": ["audio"],
                "instructions": "Read the following text aloud word-for-word in natural, crisp Turkish (or the text's language), adding zero extra words before or after:\n\(text)"
            ]
        ]
        try await sendJSON(payload)
    }

    private func cancelActiveTurn() {
        brainTask?.cancel()
        brainTask = nil
        brainTurnGeneration += 1
        isSpeakingProgressCue = false
        isModelSpeaking = false
        isProcessing = false
        GlassesMediaPlayer.shared.setDucked(false)
        onInterrupted?()
        Task { try? await sendJSON(["type": "response.cancel"]) }
    }

    /// Strips emojis, markdown symbols, and raw URLs so the Realtime synthesizer speaks cleanly.
    nonisolated static func cleanForVerbatimSpeech(_ raw: String) -> String {
        var s = raw
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
        // Strip markdown links [label](url) -> label
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\([^)]+\)"#, with: "$1", options: .regularExpression)
        // Strip bare URLs
        s = s.replacingOccurrences(of: #"https?://\S+"#, with: "", options: .regularExpression)
        // Strip emoji / pictographs (> U+1F300) so the voice never reads emoji descriptions
        let filteredScalars = s.unicodeScalars.filter { scalar in
            !(0x1F300...0x1FAFF).contains(scalar.value) && !(0x2600...0x27BF).contains(scalar.value)
        }
        s = String(String.UnicodeScalarView(filteredScalars))
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return ChatGPTSubscription.capForSpeech(s.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    // MARK: - Send JSON & Receive Loop

    private func sendJSON(_ object: [String: Any]) async throws {
        guard let webSocket = webSocket else { throw AIBackendError.notConnected }
        let data = try JSONSerialization.data(withJSONObject: object)
        try await webSocket.send(.string(String(decoding: data, as: UTF8.self)))
    }

    private func startReceiving() {
        receiveTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self = self, let webSocket = self.webSocket else { break }
                do {
                    let message = try await webSocket.receive()
                    await self.handleMessage(message)
                } catch {
                    if !Task.isCancelled {
                        print("[OpenAIRealtime] Receive error: \(error)")
                        await self.handleDisconnect()
                    }
                    break
                }
            }
        }
    }

    private func handleMessage(_ message: URLSessionWebSocketTask.Message) async {
        guard let data = extractData(from: message),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return
        }

        switch type {
        case "session.created":
            do {
                try await sendSessionUpdate()
                isSessionReady = true
            } catch {
                print("[OpenAIRealtime] session.update failed: \(error)")
            }

        case "session.updated":
            isSessionReady = true

        case "input_audio_buffer.speech_started":
            // Instant barge-in: flush queued audio playback, cancel in-flight brain call & active speech.
            lastActivityAt = Date()
            GlassesMediaPlayer.shared.setDucked(true)
            cancelActiveTurn()
            isProcessing = true

        case "response.output_audio.delta":
            if let b64 = json["delta"] as? String, let audio = Data(base64Encoded: b64) {
                isModelSpeaking = true
                isProcessing = true
                onAudioReceived?(audio)
            }

        case "conversation.item.input_audio_transcription.completed":
            let itemID = json["item_id"] as? String ?? "current"
            let transcript = (json["transcript"] as? String ?? inputTranscriptionDeltas[itemID] ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            inputTranscriptionDeltas.removeValue(forKey: itemID)
            if !transcript.isEmpty {
                onInputTranscription?(transcript, true)
                handleCompletedUserTranscript(transcript)
            }

        case "conversation.item.input_audio_transcription.delta":
            let itemID = json["item_id"] as? String ?? "current"
            let delta = json["delta"] as? String ?? ""
            if !delta.isEmpty {
                let transcript = Self.mergeInputTranscription(inputTranscriptionDeltas[itemID] ?? "", with: delta)
                inputTranscriptionDeltas[itemID] = transcript
                onInputTranscription?(transcript, false)
            }

        case "response.done":
            lastActivityAt = Date()
            isModelSpeaking = false
            if isSpeakingProgressCue {
                isSpeakingProgressCue = false
            } else {
                isProcessing = false
                GlassesMediaPlayer.shared.setDucked(false)
                onTurnComplete?()
            }

        case "error":
            let detail = ((json["error"] as? [String: Any])?["message"] as? String) ?? "unknown error"
            // Ignore benign "response_cancel_not_active" when cancelling an already-finished response
            if !detail.lowercased().contains("no active response") {
                print("[OpenAIRealtime] Server error: \(detail)")
                lastError = detail
            }

        default:
            break
        }
    }

    private func extractData(from message: URLSessionWebSocketTask.Message) -> Data? {
        switch message {
        case .data(let d): return d
        case .string(let s): return Data(s.utf8)
        @unknown default: return nil
        }
    }

    private func handleDisconnect() async {
        connectionState = .disconnected
        onConnectionStateChanged?(connectionState)
        closeWebSocket()
        onDisconnected?()
    }

    // MARK: - Mac mini LAN/Tailscale Key Bootstrap

    struct BootstrapPayload {
        let apiKey: String
        let realtimeModel: String
        let chatModel: String
        let voice: String
    }

    nonisolated static func fetchBootstrapFromBridge(candidateURLs: [String], token: String) async -> BootstrapPayload? {
        let preferred = candidateURLs.first ?? ""
        let roots = await MacBridgeResolver.shared.orderedRoots(preferred: preferred)
        for root in roots {
            var req = URLRequest(url: root.appendingPathComponent("openai/bootstrap"))
            req.timeoutInterval = 3.5
            let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedToken.isEmpty {
                req.setValue("Bearer \(trimmedToken)", forHTTPHeaderField: "Authorization")
            }
            do {
                let (data, resp) = try await URLSession.shared.data(for: req)
                guard (resp as? HTTPURLResponse)?.statusCode == 200,
                      let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let key = json["apiKey"] as? String, key.hasPrefix("sk-") else { continue }
                return BootstrapPayload(
                    apiKey: key,
                    realtimeModel: (json["realtimeModel"] as? String) ?? "gpt-realtime-2.1-mini",
                    chatModel: (json["chatModel"] as? String) ?? "gpt-6.3-astra",
                    voice: (json["voice"] as? String) ?? "marin"
                )
            } catch {
                continue
            }
        }
        return nil
    }
}

// MARK: - GeminiLiveService conformance

extension GeminiLiveService: LiveVideoService {
    var inputSampleRate: Int { Constants.GeminiLive.inputSampleRate }
    var outputSampleRate: Int { Constants.GeminiLive.outputSampleRate }
}
