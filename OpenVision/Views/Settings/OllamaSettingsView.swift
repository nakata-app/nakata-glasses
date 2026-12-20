// OpenVision - OllamaSettingsView.swift
// Local / LAN / Tailscale Ollama: URL, optional key, model (with a live model list).

import SwiftUI

struct OllamaSettingsView: View {
    @EnvironmentObject var settingsManager: SettingsManager

    @State private var models: [String] = []
    @State private var isFetching = false
    @State private var error: String?

    var body: some View {
        Form {
            Section {
                TextField("http://100.x.y.z:11434", text: $settingsManager.settings.ollamaBaseURL)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("API key (optional)", text: $settingsManager.settings.ollamaAPIKey)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } header: {
                Text("Server")
            } footer: {
                Text("Use the Mac mini's Tailscale or LAN address (localhost is the phone itself). A key is only needed behind an authenticating proxy.")
            }

            Section {
                TextField("Model", text: $settingsManager.settings.ollamaModel)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                Button {
                    Task { await fetch() }
                } label: {
                    HStack {
                        Text("Fetch Live Models")
                        Spacer()
                        if isFetching { ProgressView() }
                    }
                }
                .disabled(isFetching)
                if !models.isEmpty {
                    Picker("Installed", selection: $settingsManager.settings.ollamaModel) {
                        ForEach(modelChoices, id: \.self) { Text($0).tag($0) }
                    }
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundColor(.orange)
                }
            } header: {
                Text("Model")
            } footer: {
                Text("Pick a vision-capable model (e.g. gemma4, qwen-vl, llama vision) so glasses photos can be analyzed.")
            }
        }
        .navigationTitle("Ollama")
        .navigationBarTitleDisplayMode(.inline)
    }

    /// The live list, plus the saved model if the server doesn't list it (so the Picker always has a tag).
    private var modelChoices: [String] {
        let current = settingsManager.settings.ollamaModel
        return models.contains(current) || current.isEmpty ? models : [current] + models
    }

    private func fetch() async {
        isFetching = true
        error = nil
        defer { isFetching = false }
        do {
            models = try await OllamaService.fetchModels(
                baseURL: settingsManager.settings.ollamaBaseURL, apiKey: settingsManager.settings.ollamaAPIKey)
            if models.isEmpty { error = "The server returned no models." }
        } catch {
            self.error = error.localizedDescription
        }
    }
}

#Preview {
    NavigationStack { OllamaSettingsView().environmentObject(SettingsManager.shared) }
}
