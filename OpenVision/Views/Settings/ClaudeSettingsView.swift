// OpenVision - ClaudeSettingsView.swift
// Anthropic Claude: API key, base URL and model.

import SwiftUI

struct ClaudeSettingsView: View {
    @EnvironmentObject var settingsManager: SettingsManager

    static let presets = [
        "claude-sonnet-5-5", "claude-opus-5-5", "claude-fable-5-1", "claude-sonnet-4-6", "claude-haiku-5-5",
    ]

    var body: some View {
        Form {
            Section {
                SecureField("sk-ant-\u{2026}", text: $settingsManager.settings.claudeAPIKey)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } header: {
                Text("API Key")
            } footer: {
                if settingsManager.settings.claudeAPIKey.isEmpty {
                    Label("Required for Claude", systemImage: "exclamationmark.triangle.fill")
                        .foregroundColor(.orange).font(.caption)
                } else {
                    Label("API key configured", systemImage: "checkmark.circle.fill")
                        .foregroundColor(.green).font(.caption)
                }
            }

            Section {
                ForEach(Self.presets, id: \.self) { model in
                    Button {
                        settingsManager.settings.claudeModel = model
                    } label: {
                        HStack {
                            Text(model).foregroundColor(.primary)
                            Spacer()
                            if settingsManager.settings.claudeModel == model {
                                Image(systemName: "checkmark").foregroundColor(Theme.accent)
                            }
                        }
                    }
                }
                TextField("Model", text: $settingsManager.settings.claudeModel)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } header: {
                Text("Model")
            } footer: {
                Text("Photos from the glasses are sent as vision input. Say \"Claude'a ge\u{00e7}\" to switch by voice.")
            }

            Section {
                TextField("https://api.anthropic.com", text: $settingsManager.settings.claudeBaseURL)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
            } header: {
                Text("Endpoint")
            } footer: {
                Text("Default is Anthropic. Point it at an Anthropic-compatible gateway if you use one.")
            }
        }
        .navigationTitle("Claude")
        .navigationBarTitleDisplayMode(.inline)
    }
}

#Preview {
    NavigationStack { ClaudeSettingsView().environmentObject(SettingsManager.shared) }
}
