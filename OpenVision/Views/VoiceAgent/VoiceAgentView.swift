// OpenVision - VoiceAgentView.swift
// Beautiful main voice conversation UI with glassmorphism design.
//
// MVVM: this view only renders state and forwards interactions — every piece of orchestration
// (session lifecycle, command routing, live video, TTS streaming) lives in VoiceAgentViewModel.

import SwiftUI
import UIKit

struct VoiceAgentView: View {
    // MARK: - Environment

    @EnvironmentObject var settingsManager: SettingsManager
    @EnvironmentObject var glassesManager: GlassesManager

    // MARK: - ViewModel

    @StateObject private var viewModel = VoiceAgentViewModel()
    @AppStorage("nakata.directChat") private var directChat = false
    @ObservedObject private var realtime = OpenAIRealtimeService.shared

    // MARK: - Observed services
    // Only the services whose @Published state the body reacts to directly. They are the same
    // singletons the ViewModel drives — observed here purely so onChange fires.

    @StateObject private var voiceCommandService = VoiceCommandService.shared
    @StateObject private var ttsService = TTSService.shared
    @StateObject private var kokoroTTS = KokoroTTSService.shared
    @StateObject private var grokTTS = CloudTTSService.grok
    @StateObject private var openAITTS = CloudTTSService.openAI
    @StateObject private var documentFocus = DocumentFocus.shared
    @StateObject private var meetingNotes = MeetingNotesController.shared

    // MARK: - Body

    var body: some View {
        ZStack {
            // Beautiful animated background
            AnimatedBackground()

            // Particle effects
            ParticleEffect(particleCount: 30)
                .opacity(0.5)

            // Main content — the orb stays vertically centered and STABLE. The transcript is a
            // separate overlay (below) so it can never push the orb around.
            VStack(spacing: 0) {
                topBar
                    .padding(.top, 8)
                // Document-focus pill: visible whenever a document is "open" so the mode is never
                // silently steering answers. Tap to release focus.
                if let doc = documentFocus.activeDocument {
                    HStack(spacing: 6) {
                        Image(systemName: "book.fill").font(.caption2)
                        Text(doc.title).font(.caption.bold()).lineLimit(1)
                        Image(systemName: "xmark.circle.fill").font(.caption2).opacity(0.7)
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.indigo.opacity(0.8)))
                    .padding(.top, 8)
                    .onTapGesture { documentFocus.deactivate() }
                    .transition(.opacity)
                }
                if meetingNotes.isActive {
                    meetingBanner
                        .padding(.top, 8)
                        .transition(.opacity)
                } else if meetingNotes.summarizingID != nil {
                    HStack(spacing: 6) {
                        ProgressView().tint(.white).scaleEffect(0.7)
                        Text("Toplantı özeti yazılıyor…").font(.caption.bold())
                    }
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(Color.black.opacity(0.55)))
                    .padding(.top, 8)
                    .transition(.opacity)
                }
                if glassesManager.isStreaming {
                    liveCameraPreviewBanner
                        .padding(.top, 10)
                        .transition(.opacity)
                }
                Spacer()
                centerContent
                Spacer()
            }

            // Transcript floats over the bottom; growing text stays inside its own card and doesn't
            // move the orb.
            if settingsManager.settings.showTranscripts
                && (!viewModel.userTranscript.isEmpty || !viewModel.aiTranscript.isEmpty || viewModel.agentState == .thinking) {
                VStack {
                    Spacer()
                    transcriptArea
                        .padding(.bottom, 28)
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Error overlay
            if let error = viewModel.errorMessage {
                errorOverlay(error)
            }
        }
        // Animate the state text and the transcript's appear/disappear only — NOT every streamed
        // token (the old .spring on userTranscript/aiTranscript sprang the whole view and jostled
        // the orb on every word).
        .animation(.easeInOut(duration: 0.3), value: viewModel.agentState)
        .animation(.easeInOut(duration: 0.35), value: viewModel.userTranscript.isEmpty)
        .animation(.easeInOut(duration: 0.35), value: viewModel.aiTranscript.isEmpty)
        .onAppear { viewModel.onAppear() }
        .onDisappear { viewModel.onDisappear() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            viewModel.refreshPermissions()
        }
        .task {
            await viewModel.requestSpeechAuthorization()
        }
        // Observe TTS state changes
        .onChange(of: ttsService.isSpeaking) { isSpeaking in
            viewModel.ttsSpeakingChanged(isSpeaking)
        }
        .onChange(of: kokoroTTS.isSpeaking) { speaking in
            viewModel.neuralSpeakingChanged(speaking)
        }
        .onChange(of: grokTTS.isSpeaking) { _, speaking in
            viewModel.neuralSpeakingChanged(speaking)
        }
        .onChange(of: openAITTS.isSpeaking) { _, speaking in
            viewModel.neuralSpeakingChanged(speaking)
        }
        // Control thinking sound based on agent state
        .onChange(of: viewModel.agentState) { newState in
            viewModel.agentStateChanged(newState)
        }
        // Observe VoiceCommandService state changes
        .onChange(of: voiceCommandService.state) { newState in
            viewModel.voiceStateChanged(newState)
        }
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack {
            // AI Backend status (or Live mode indicator)
            if viewModel.isLiveVideoMode {
                Button {
                    viewModel.toggleLiveMode()
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(.white)
                            .frame(width: 8, height: 8)
                        Text("NAKATA CANLI")
                            .font(.caption.bold())
                            .foregroundColor(.white)
                        Image(systemName: "waveform")
                            .font(.caption)
                            .foregroundColor(.white)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.red.opacity(0.85)))
                }
            } else {
                StatusPill(
                    status: settingsManager.settings.backendDisplayName,
                    color: viewModel.agentState == .idle ? .gray : .green,
                    isConnected: viewModel.agentState != .idle && viewModel.agentState != .connecting
                )
                if viewModel.canStartLiveMode {
                    Button {
                        viewModel.toggleLiveMode()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "waveform")
                            Text("Canlı")
                        }
                        .font(.caption.bold())
                        .foregroundColor(.black.opacity(0.9))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Capsule().fill(Theme.buttonGradient))
                    }
                }
            }

            Spacer()

            // Transient "Saved to Photos" / failure status after a recording finishes.
            if let status = viewModel.recordingStatus {
                Text(status)
                    .font(.caption.bold())
                    .foregroundColor(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .transition(.opacity)
            }

            // Continuous Live Camera ("Sabit Kamera") toggle button — always visible on top bar
            Button {
                viewModel.toggleContinuousCamera()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: (viewModel.isContinuousCameraEnabled || glassesManager.isStreaming) ? "video.fill" : "video")
                        .font(.subheadline)
                    if viewModel.isContinuousCameraEnabled || glassesManager.isStreaming {
                        Text("Kamera")
                            .font(.caption2.bold())
                    }
                }
                .foregroundColor((viewModel.isContinuousCameraEnabled || glassesManager.isStreaming) ? .black : .white)
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(
                    Capsule().fill(
                        (viewModel.isContinuousCameraEnabled || glassesManager.isStreaming)
                            ? AnyShapeStyle(Theme.buttonGradient)
                            : AnyShapeStyle(.ultraThinMaterial)
                    )
                )
            }
            .accessibilityLabel(viewModel.isContinuousCameraEnabled ? "Sabit kamerayı kapat" : "Sabit kamerayı aç")

            // Meeting notes: transcribe on the phone, summarise at the end.
            Button {
                viewModel.toggleMeetingNotes()
            } label: {
                Image(systemName: meetingNotes.isActive ? "stop.circle.fill" : "note.text")
                    .font(.title3)
                    .foregroundColor(meetingNotes.isActive ? .orange : .white)
                    .padding(.horizontal, 3)
            }
            .accessibilityLabel(meetingNotes.isActive ? "Toplantı notunu durdur" : "Toplantı notu başlat")

            // POV recording toggle (glasses video + as-heard audio → Photos).
            if glassesManager.isRegistered {
                Button {
                    viewModel.toggleRecording()
                } label: {
                    Image(systemName: viewModel.isRecording ? "stop.circle.fill" : "record.circle")
                        .font(.title3)
                        .foregroundColor(viewModel.isRecording ? .red : .white)
                        .padding(.horizontal, 3)
                }
                .accessibilityLabel(viewModel.isRecording ? "Kaydı durdur" : "Video kaydet")
            }

            // Glasses status
            HStack(spacing: 8) {
                Image(systemName: "eyeglasses")
                    .foregroundColor(glassesManager.isRegistered ? .green : .gray)

                if glassesManager.isStreaming {
                    Circle()
                        .fill(.red)
                        .frame(width: 8, height: 8)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background(
                Capsule()
                    .fill(.ultraThinMaterial)
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(0.1), lineWidth: 1)
                    )
            )
        }
        .padding(.horizontal)
    }

    // MARK: - Meeting banner

    /// Elapsed time, the words being transcribed now, and a Stop button.
    private var meetingBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Circle().fill(.orange).frame(width: 8, height: 8)
                Text("Not alınıyor").font(.caption.bold())
                if let started = meetingNotes.startedAt {
                    TimelineView(.periodic(from: started, by: 1)) { context in
                        Text(MeetingNotesLogic.clock(context.date.timeIntervalSince(started)))
                            .font(.caption.monospacedDigit())
                            .opacity(0.8)
                    }
                }
                Spacer()
                Button("Bitir") { viewModel.toggleMeetingNotes() }
                    .font(.caption.bold())
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(Color.orange))
            }
            Text(meetingNotes.statusLine
                 ?? (meetingNotes.liveLine.isEmpty
                     ? "Bitirmek için \(MeetingNotesLogic.stopHint(localeID: settingsManager.settings.meetingLanguage)) deyin."
                     : meetingNotes.liveLine))
                .font(.caption)
                .lineLimit(2)
                .truncationMode(.head)
                .opacity(0.85)
        }
        .foregroundColor(.white)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial))
        .padding(.horizontal)
        .accessibilityElement(children: .contain)
    }

    // MARK: - Live Camera Preview ("Sabit Kamera")

    private var liveCameraPreviewBanner: some View {
        HStack(spacing: 12) {
            Group {
                if let frame = glassesManager.lastFrame {
                    Image(uiImage: frame)
                        .resizable()
                        .scaledToFill()
                } else {
                    ZStack {
                        Color.black.opacity(0.5)
                        ProgressView().tint(.white).scaleEffect(0.8)
                    }
                }
            }
            .frame(width: 96, height: 64)
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(Color.green.opacity(0.6), lineWidth: 1)
            )

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Circle().fill(.green).frame(width: 7, height: 7)
                    Text("SABİT KAMERA AÇIK")
                        .font(.caption.bold())
                        .foregroundColor(.white)
                }
                Text("Gözlüğün baktığı yer canlı izleniyor")
                    .font(.caption2)
                    .foregroundColor(Theme.textSecondary)
            }

            Spacer()

            Button("Kapat") {
                Task { await viewModel.setContinuousCamera(false) }
            }
            .font(.caption.bold())
            .foregroundColor(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.red.opacity(0.8)))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14).fill(.ultraThinMaterial))
        .padding(.horizontal)
    }

    // MARK: - Center Content

    /// Map the agent state to the orb's visual mode.
    private var orbMode: SwirlOrb.Mode {
        switch viewModel.agentState {
        case .listening: return .listening
        case .speaking: return .speaking
        case .thinking, .toolRunning, .connecting: return .thinking
        case .idle, .liveVideo: return .idle
        }
    }

    private var centerContent: some View {
        VStack(spacing: 28) {
            // Heading / status prompt
            Group {
                if viewModel.agentState == .liveVideo {
                    VStack(spacing: 6) {
                        Text(glassesManager.isStreaming ? "Canlı Görüşme + Sabit Kamera" : "Canlı Sesli Görüşme Açık")
                            .font(.headline)
                            .foregroundColor(Theme.heading)
                        if realtime.connectionState.isUsable {
                            Button {
                                directChat.toggle()
                            } label: {
                                Label(directChat ? "Hızlı sohbet · Realtime" : "Hızlı sohbeti aç · Realtime",
                                      systemImage: directChat ? "bolt.fill" : "bolt")
                                    .font(.subheadline.bold())
                                    .frame(minHeight: 44)
                            }
                            .buttonStyle(.bordered)
                            Text(realtime.isModelSpeaking ? "Konuşuyor…" : realtime.isProcessing ? "Yanıt hazırlanıyor…" : "Dinliyor…")
                                .font(.caption)
                                .foregroundColor(Theme.textSecondary)
                        }
                    }
                } else if viewModel.agentState == .idle {
                    Text(VoiceStartHint.text(meeting: meetingNotes.isActive,
                                             enabled: settingsManager.settings.wakeWordEnabled,
                                             listening: voiceCommandService.isListening,
                                             word: settingsManager.settings.wakeWord))
                        .font(.headline)
                        .foregroundColor(Theme.heading)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 16)
                }
            }
            .transition(.opacity)

            let active = viewModel.isSessionActive || viewModel.isLiveVideoMode
            let blocked = meetingNotes.isActive && !active
            let action = active ? "Görüşmeyi bitir" : "Konuşmaya başla"
            Button {
                viewModel.toggleSession()
            } label: {
                VStack(spacing: 12) {
                    SwirlOrb(mode: orbMode, size: 250)
                    if !blocked {
                        Label(action, systemImage: active ? "stop.fill" : "mic.fill")
                            .font(.headline)
                            .padding(.horizontal, 20)
                            .frame(minHeight: 44)
                            .background(Capsule().fill(Theme.accent.opacity(0.18)))
                    }
                }
                .foregroundColor(Theme.textPrimary)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(blocked)
            .accessibilityLabel(Text(blocked ? "Toplantı sürüyor" : action))

            if viewModel.agentState != .idle && viewModel.agentState != .liveVideo {
                Text(viewModel.agentState.displayText)
                    .font(.title3)
                    .foregroundColor(Theme.textPrimary)
            }

            // Tool status
            if let tool = viewModel.currentToolName, viewModel.agentState == .toolRunning {
                ToolStatusView(toolName: tool, isRunning: true)
                    .transition(.scale.combined(with: .opacity))
            }
        }
    }

    // MARK: - Transcript Area

    // Bubbles float directly over the background (no outer card box — the old GlassCard wrapper
    // was a mostly-empty gray slab).
    private var transcriptArea: some View {
        TranscriptView(
            userText: viewModel.userTranscript,
            aiText: viewModel.aiTranscript,
            isAIStreaming: viewModel.agentState == .speaking
        )
        .padding(.horizontal, 20)
    }

    // MARK: - Error Overlay

    private func errorOverlay(_ message: String) -> some View {
        VStack {
            Spacer()

            HStack {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange)

                VStack(alignment: .leading, spacing: 8) {
                    Text(message).font(.subheadline)
                    if viewModel.offersPermissionSettings {
                        Button("iPhone Ayarlarını Aç") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .font(.subheadline.bold())
                        .buttonStyle(.bordered)
                    }
                }
                .foregroundColor(.white)

                Spacer()

                Button {
                    viewModel.errorMessage = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.white.opacity(0.6))
                }
            }
            .padding()
            .background(
                RoundedRectangle(cornerRadius: 16)
                    .fill(Color.red.opacity(0.8))
                    .overlay(
                        RoundedRectangle(cornerRadius: 16)
                            .stroke(Color.white.opacity(0.2), lineWidth: 1)
                    )
            )
            .padding(.horizontal)
            .padding(.bottom, 150)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }
}

#Preview {
    VoiceAgentView()
        .environmentObject(SettingsManager.shared)
        .environmentObject(GlassesManager.shared)
        .preferredColorScheme(.dark)
}

enum VoiceStartHint {
    static func text(meeting: Bool, enabled: Bool, listening: Bool, word: String) -> String {
        if meeting { return "Konuşmak için önce toplantıyı bitir" }
        if enabled && listening && !word.isEmpty { return "“\(word)” de veya dokun" }
        return "Nakata ile konuş"
    }
}
