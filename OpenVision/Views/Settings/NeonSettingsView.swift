// OpenVision - NeonSettingsView.swift
// Gemini Neon (Google AI Pro OAuth) through the Mac mini bridge.

import SwiftUI

struct NeonSettingsView: View {
    @EnvironmentObject var settingsManager: SettingsManager

    @State private var isTesting = false
    @State private var status: String?
    @State private var statusIsError = false

    static let presets: [(id: String, label: String)] = [
        ("gemini-4-neon-low", "Neon Low \u{2014} hızlı"),
        ("gemini-4-neon-medium", "Neon Medium \u{2014} önerilen"),
        ("gemini-4-neon-high", "Neon High \u{2014} deep reasoning"),
        ("gemini-4-carbon-medium", "Carbon Medium"),
        ("gemini-helium", "Helium \u{2014} fast"),
    ]

    var body: some View {
        Form {
            Section {
                Button("Neon Medium’u kullan") {
                    settingsManager.settings.neonModel = "gemini-4-neon-medium"
                    settingsManager.settings.aiBackend = .neon
                    settingsManager.saveNow()
                }
            } footer: {
                Text("Nakata yanıtın uzunluğunu konuşmaya göre ayarlar. “Kısaca” veya “detaylandır” diyebilirsin. Canlı ses açıksa OpenAI ses ücretleri geçerlidir.")
            }

            Section {
                TextField("http://100.x.y.z:8788", text: $settingsManager.settings.neonBridgeURL)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("Bearer token (optional)", text: $settingsManager.settings.neonAuthToken)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } header: {
                Text("Mac Bridge")
            } footer: {
                Text("Run bridge/neon-glasses-bridge.ts on the Mac mini (it uses the signed-in Antigravity session) and enter its Tailscale or LAN address. Set the token only if the bridge was started with NEON_BRIDGE_TOKEN.")
            }

            Section {
                ForEach(Self.presets, id: \.id) { preset in
                    Button {
                        settingsManager.settings.neonModel = preset.id
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(preset.label).foregroundColor(.primary)
                                Text(preset.id).font(.caption).foregroundColor(.secondary)
                            }
                            Spacer()
                            if settingsManager.settings.neonModel == preset.id {
                                Image(systemName: "checkmark").foregroundColor(Theme.accent)
                            }
                        }
                    }
                }
                TextField("Model", text: $settingsManager.settings.neonModel)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } header: {
                Text("Model")
            } footer: {
                Text("Say \"Neon'a ge\u{00e7}\" or \"Neon High'a ge\u{00e7}\" to switch by voice.")
            }

            Section {
                Button {
                    Task { await test() }
                } label: {
                    HStack {
                        Text("Test Connection")
                        Spacer()
                        if isTesting { ProgressView() }
                    }
                }
                .disabled(isTesting)
                if let status {
                    Label(status, systemImage: statusIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(statusIsError ? .orange : .green)
                }
            }
        }
        .navigationTitle("Gemini Neon")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func test() async {
        isTesting = true
        status = nil
        defer { isTesting = false }
        do {
            let models = try await NeonService.testConnection(
                baseURL: settingsManager.settings.neonBridgeURL, token: settingsManager.settings.neonAuthToken)
            status = "Connected \u{2014} \(models.count) models available"
            statusIsError = false
        } catch {
            status = error.localizedDescription
            statusIsError = true
        }
    }
}

#Preview {
    NavigationStack { NeonSettingsView().environmentObject(SettingsManager.shared) }
}
