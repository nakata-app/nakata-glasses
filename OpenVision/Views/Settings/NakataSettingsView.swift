// OpenVision - NakataSettingsView.swift
// Mac mini Nakata Gateway: server URL, token and profile.

import SwiftUI

struct NakataSettingsView: View {
    @EnvironmentObject var settingsManager: SettingsManager

    @State private var isTesting = false
    @State private var status: String?
    @State private var statusIsError = false

    var body: some View {
        Form {
            Section {
                TextField("http://100.x.y.z:8787", text: $settingsManager.settings.nakataServerURL)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                SecureField("Gateway token", text: $settingsManager.settings.nakataAuthToken)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
                TextField("Profile", text: $settingsManager.settings.nakataProfile)
                    .autocapitalization(.none)
                    .autocorrectionDisabled()
            } header: {
                Text("Gateway")
            } footer: {
                Text("The Nakata gateway on your Mac mini (nakata-gateway, API channel). It runs the full agent with your workspace, tools and memory. Text only: camera photos are not sent to it.")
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
        .navigationTitle("Nakata Gateway")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func test() async {
        isTesting = true
        status = nil
        defer { isTesting = false }
        do {
            try await NakataService.testConnection(
                serverURL: settingsManager.settings.nakataServerURL, token: settingsManager.settings.nakataAuthToken)
            status = "Gateway reachable"
            statusIsError = false
        } catch {
            status = error.localizedDescription
            statusIsError = true
        }
    }
}

#Preview {
    NavigationStack { NakataSettingsView().environmentObject(SettingsManager.shared) }
}
