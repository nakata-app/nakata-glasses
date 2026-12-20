// OpenVision - OpenAISettingsView.swift
// OpenAI (and OpenAI-compatible) backend configuration: API key, or ChatGPT subscription sign-in.

import SwiftUI

struct OpenAISettingsView: View {
    @EnvironmentObject var settingsManager: SettingsManager
    @Environment(\.dismiss) private var dismiss

    @State private var authMode: OpenAIAuthMode = .apiKey
    @State private var apiKey: String = ""
    @State private var model: String = "gpt-6.3-astra"
    @State private var baseURL: String = "https://api.openai.com/v1"
    @State private var liveByDefault: Bool = true
    @State private var realtimeModel: String = "gpt-realtime-2.1-mini"
    @State private var realtimeVoice: String = "marin"
    @State private var isSyncingBridge = false
    @State private var bridgeSyncMessage: String?

    static let liveVoices = ["marin", "cedar", "coral", "sage", "verse", "ash", "ballad", "shimmer"]

    // ChatGPT subscription
    @State private var subscriptionModel: String = ChatGPTSubscription.defaultModel
    @State private var isSignedIn = OAuthTokenStore.shared.isSignedIn(ChatGPTSubscription.provider)
    @State private var isSigningIn = false
    @State private var subscriptionModels: [ChatGPTSubscription.Model] = []
    @State private var subscriptionError: String?

    var body: some View {
        Form {
            Section {
                Picker("Connect With", selection: $authMode) {
                    ForEach(OpenAIAuthMode.allCases) { mode in
                        ConnectMethodRow(title: mode.displayName, summary: mode.summary, icon: mode.icon).tag(mode)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("Connect With")
            }

            switch authMode {
            case .apiKey: apiKeySections
            case .chatGPTSubscription: subscriptionSections
            }
        }
        .navigationTitle("OpenAI")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            authMode = settingsManager.settings.openAIAuthMode
            apiKey = settingsManager.settings.openAIAPIKey
            model = settingsManager.settings.openAIModel
            baseURL = settingsManager.settings.openAIBaseURL
            liveByDefault = settingsManager.settings.openAILiveByDefault
            realtimeModel = settingsManager.settings.openAIRealtimeModel
            realtimeVoice = settingsManager.settings.openAIRealtimeVoice
            subscriptionModel = settingsManager.settings.openAISubscriptionModel
            isSignedIn = OAuthTokenStore.shared.isSignedIn(ChatGPTSubscription.provider)
        }
        .task(id: isSignedIn) { await loadSubscriptionModels() }
        .onDisappear { saveSettings() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { saveSettings(); dismiss() }
            }
        }
    }

    // MARK: - API key

    @ViewBuilder
    private var apiKeySections: some View {
        // API Key
        Section {
            VStack(alignment: .leading, spacing: 4) {
                Text("API Key")
                    .font(.caption)
                    .foregroundColor(.secondary)
                SecureField("sk-…", text: $apiKey)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            }

            Button {
                Task { await syncFromMacBridge() }
            } label: {
                HStack {
                    Label("Sync API Key from Mac Bridge", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    if isSyncingBridge { ProgressView() }
                }
            }
            .disabled(isSyncingBridge)

            if let bridgeSyncMessage {
                Text(bridgeSyncMessage)
                    .font(.caption)
                    .foregroundColor(apiKey.isEmpty ? .orange : .green)
            }
        } header: {
            Text("Authentication")
        } footer: {
            if apiKey.isEmpty {
                Label("Tap 'Sync API Key from Mac Bridge' on Wi-Fi/Tailscale or paste sk-…", systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange).font(.caption)
            } else {
                Label("API key stored in iOS Keychain (works on Wi-Fi & 5G)", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green).font(.caption)
            }
        }

        // GPT Live (Realtime Voice + Vision)
        Section {
            Toggle(isOn: $liveByDefault) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Direct GPT Live Voice")
                    Text("Tapping the main orb starts zero-lag Realtime voice")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            TextField("Realtime Model", text: $realtimeModel)
                .autocapitalization(.none)
                .autocorrectionDisabled()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(["gpt-realtime-2.1-mini", "gpt-realtime-2.1", "gpt-realtime"], id: \.self) { preset in
                        Button(preset) { realtimeModel = preset }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }

            Picker("Live Voice", selection: $realtimeVoice) {
                ForEach(Self.liveVoices, id: \.self) { v in
                    Text(v.capitalized).tag(v)
                }
            }
        } header: {
            Text("GPT Live (Realtime)")
        } footer: {
            Text("Decoupled Architecture: Realtime provides 24 kHz voice + Turkish gpt-4o-transcribe ear, while all intelligence & Mac/phone tools run on your Frontier Brain (gpt-6.3-astra, OAuth Gemini Neon, Claude, or Nakata).")
        }

        // Model
        Section {
            TextField("Model", text: $model)
                .autocapitalization(.none)
                .autocorrectionDisabled()
            ScrollView(.horizontal, showsIndicators: false) {
                HStack {
                    ForEach(["gpt-6.3-astra", "gpt-6-astra", "gpt-5.4-mini", "gpt-4o"], id: \.self) { preset in
                        Button(preset) { model = preset }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                }
            }
        } header: {
            Text("Chat & Photo Model")
        } footer: {
            Text("Used for one-shot photo Q&A, meeting summaries, and tool calls when Direct GPT Live is off.")
        }

        // Endpoint (for OpenAI-compatible servers)
        Section {
            TextField("Base URL", text: $baseURL)
                .autocapitalization(.none)
                .autocorrectionDisabled()
                .keyboardType(.URL)
        } header: {
            Text("Endpoint")
        } footer: {
            Text("Default is OpenAI. Point this at any OpenAI-compatible API (OpenRouter, a local server, etc.). No trailing slash.")
        }

        // Help
        Section {
            Link(destination: URL(string: "https://platform.openai.com/api-keys")!) {
                HStack {
                    Text("Get API Key")
                    Spacer()
                    Image(systemName: "arrow.up.right.square").foregroundColor(.secondary)
                }
            }
        } header: {
            Text("Help")
        } footer: {
            Text("OpenAI is a cloud backend for text and vision (photos). Useful for verifying the cloud command + camera path.")
        }
    }

    // MARK: - ChatGPT subscription

    @ViewBuilder
    private var subscriptionSections: some View {
        Section {
            if isSignedIn {
                Label("Signed in to ChatGPT", systemImage: "checkmark.circle.fill")
                    .foregroundColor(.green)
                Button("Sign Out", role: .destructive) {
                    OAuthTokenStore.shared.signOut(ChatGPTSubscription.provider)
                    isSignedIn = false
                    subscriptionModels = []
                }
            } else {
                Button {
                    Task { await signIn() }
                } label: {
                    HStack {
                        Text("Sign in with ChatGPT")
                        Spacer()
                        if isSigningIn { ProgressView() }
                    }
                }
                .disabled(isSigningIn)
            }
        } header: {
            Text("Account")
        } footer: {
            if let subscriptionError {
                Label(subscriptionError, systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.orange).font(.caption)
            } else {
                Text("Signs in the same way as the Codex CLI. This isn't an official OpenAI API, so it can change or stop working.")
            }
        }

        Section {
            if subscriptionModels.isEmpty {
                TextField("Model", text: $subscriptionModel)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } else {
                Picker("Model", selection: $subscriptionModel) {
                    ForEach(modelChoices) { model in
                        Text(model.displayName).tag(model.slug)
                    }
                }
            }
        } header: {
            Text("Model")
        } footer: {
            Text("Models available on your plan. Smaller models answer faster, which matters for voice.")
        }
    }

    /// The live list, plus the saved model if the server no longer lists it (so the Picker
    /// always has a matching tag).
    private var modelChoices: [ChatGPTSubscription.Model] {
        if subscriptionModels.contains(where: { $0.slug == subscriptionModel }) { return subscriptionModels }
        return [ChatGPTSubscription.Model(slug: subscriptionModel, displayName: subscriptionModel)] + subscriptionModels
    }

    private func signIn() async {
        isSigningIn = true
        subscriptionError = nil
        defer { isSigningIn = false }
        do {
            try await OAuthSignIn.signIn(ChatGPTSubscription.provider)
            isSignedIn = true
        } catch OAuthError.cancelled {
            // User closed the sheet — nothing to report.
        } catch {
            subscriptionError = error.localizedDescription
        }
    }

    private func loadSubscriptionModels() async {
        guard isSignedIn else { return }
        do {
            subscriptionModels = try await ChatGPTSubscription.fetchModels()
            subscriptionError = nil
        } catch is CancellationError {
            // SwiftUI restarted the task (e.g. the sign-in state changed) — not a failure.
        } catch let error as URLError where error.code == .cancelled {
            // Same, surfaced by URLSession.
        } catch {
            subscriptionError = error.localizedDescription
            isSignedIn = OAuthTokenStore.shared.isSignedIn(ChatGPTSubscription.provider)
        }
    }

    private func syncFromMacBridge() async {
        isSyncingBridge = true
        bridgeSyncMessage = nil
        defer { isSyncingBridge = false }
        let candidates = [
            settingsManager.settings.neonBridgeURL,
            "http://192.168.0.14:8788",
            "http://100.84.4.35:8788"
        ]
        if let payload = await OpenAIRealtimeService.fetchBootstrapFromBridge(
            candidateURLs: candidates,
            token: settingsManager.settings.neonAuthToken
        ) {
            apiKey = payload.apiKey
            realtimeModel = payload.realtimeModel
            model = payload.chatModel
            realtimeVoice = payload.voice
            liveByDefault = true
            saveSettings()
            bridgeSyncMessage = "Synced GPT Live key (\(payload.realtimeModel) · \(payload.voice))"
        } else {
            bridgeSyncMessage = "Could not reach Mac mini bridge on 192.168.0.14:8788 or 100.84.4.35:8788"
        }
    }

    private func saveSettings() {
        settingsManager.settings.openAIAuthMode = authMode
        settingsManager.settings.openAIAPIKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsManager.settings.openAIModel = trimmedModel.isEmpty ? "gpt-6.3-astra" : trimmedModel
        var url = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if url.hasSuffix("/") { url.removeLast() }
        settingsManager.settings.openAIBaseURL = url.isEmpty ? "https://api.openai.com/v1" : url
        settingsManager.settings.openAILiveByDefault = liveByDefault
        let trimmedLiveModel = realtimeModel.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsManager.settings.openAIRealtimeModel = trimmedLiveModel.isEmpty ? "gpt-realtime-2.1-mini" : trimmedLiveModel
        settingsManager.settings.openAIRealtimeVoice = realtimeVoice.isEmpty ? "marin" : realtimeVoice
        let trimmedSubscriptionModel = subscriptionModel.trimmingCharacters(in: .whitespacesAndNewlines)
        settingsManager.settings.openAISubscriptionModel = trimmedSubscriptionModel.isEmpty
            ? ChatGPTSubscription.defaultModel : trimmedSubscriptionModel
        settingsManager.saveNow()
    }
}

#Preview {
    NavigationStack {
        OpenAISettingsView().environmentObject(SettingsManager.shared)
    }
}
