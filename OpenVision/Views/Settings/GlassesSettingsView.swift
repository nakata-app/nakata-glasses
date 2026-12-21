// OpenVision - GlassesSettingsView.swift
// Meta Ray-Ban glasses registration and status

import SwiftUI
import MWDATCore

struct GlassesSettingsView: View {
    // MARK: - Environment

    @EnvironmentObject var glassesManager: GlassesManager

    // MARK: - State

    @State private var isRegistering: Bool = false
    @State private var errorMessage: String?
    @State private var showingUnregisterConfirmation: Bool = false

    // MARK: - Body

    var body: some View {
        Form {
            // Registration Section
            Section {
                if glassesManager.isRegistered {
                    HStack {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                        Text("Kayıtlı")
                            .foregroundColor(.green)
                        Spacer()
                        Button("Kaydı Kaldır") {
                            showingUnregisterConfirmation = true
                        }
                        .foregroundColor(.red)
                        .font(.caption)
                    }
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Gözlüğünüze erişmek için uygulamayı Meta AI ile kaydedin")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        Button {
                            register()
                        } label: {
                            HStack {
                                Spacer()
                                if isRegistering {
                                    ProgressView()
                                        .padding(.trailing, 8)
                                    Text("Meta AI açılıyor...")
                                } else {
                                    Image(systemName: "person.badge.plus")
                                    Text("Uygulamayı Kaydet")
                                }
                                Spacer()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isRegistering)
                    }
                }

                if let error = errorMessage {
                    HStack {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(.orange)
                        Text(error)
                            .font(.caption)
                            .foregroundColor(.orange)
                    }
                }
            } header: {
                Text("Gözlük Kaydı")
            } footer: {
                Text("Önce Meta AI uygulamasında Ayarlar → Gözlüğünüz → Geliştirici Modu (Developer Mode) seçeneğini açın, ardından Uygulamayı Kaydet'e dokunun.")
            }

            // Device Status Section
            if glassesManager.isRegistered {
                Section {
                    HStack {
                        Text("Listelenen cihazlar")
                        Spacer()
                        Text("\(glassesManager.connectedDeviceCount)")
                            .foregroundColor(.secondary)
                    }

                    if let device = glassesManager.connectedDevice {
                        HStack {
                            Text("Seçili gözlük")
                            Spacer()
                            Text(glassesManager.deviceName ?? device)
                                .foregroundColor(.secondary)
                        }
                    }

                    if glassesManager.connectedDevice == nil {
                        Label("Gözlük bulunamadı. Gözlüğü aç, iPhone’a yaklaştır ve Bluetooth’u kontrol et.",
                              systemImage: "eyeglasses")
                            .font(.subheadline)
                    } else if let battery = glassesManager.batteryLevel {
                        HStack {
                            Text("Pil")
                            Spacer()
                            Text(glassesManager.isCharging ? "%\(battery) (Şarj oluyor)" : "%\(battery)")
                                .foregroundColor(battery <= 15 && !glassesManager.isCharging ? .red : .secondary)
                        }
                        HStack {
                            Text("Kullanım durumu")
                            Spacer()
                            Text(glassesManager.isWorn ? "Takılı" : "Takılı değil")
                                .foregroundColor(.secondary)
                        }
                    } else {
                        Text("Gözlükten durum bilgisi bekleniyor…").foregroundColor(.secondary)
                    }

                    HStack {
                        Text("Kamera Yayını")
                        Spacer()
                        if glassesManager.isStreaming {
                            HStack(spacing: 4) {
                                Circle()
                                    .fill(.red)
                                    .frame(width: 8, height: 8)
                                Text("Aktif")
                                    .foregroundColor(.red)
                            }
                        } else {
                            Text("Kapalı")
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("Bağlantı ve Cihaz Durumu")
                } footer: {
                    Text("Ray-Ban Meta Gen 3 kamera yayınını yerel Wi-Fi üzerinden aktarır. Yayın başlamazsa iOS Ayarlar'dan Nakata Glasses için Yerel Ağ erişimini açın.")
                }

                // Camera Controls
                Section {
                    Button {
                        Task {
                            await glassesManager.startStreaming()
                        }
                    } label: {
                        Label("Kamera Yayınını Başlat", systemImage: "video")
                    }
                    .disabled(glassesManager.isStreaming)

                    // Stages/updates the on-glasses developer component (DWA) via Meta AI.
                    // Sessions die with "Device unavailable"/"Session ended by device" when the
                    // DWA is missing ("DWA did not report its version" in the SDK log) — this is
                    // the SDK's recovery path for that state.
                    Button {
                        Task {
                            do {
                                try await Wearables.shared.openDATGlassesAppUpdate()
                            } catch {
                                glassesManager.errorMessage = "Gözlük uygulaması güncelleme yönlendirmesi başarısız: \(error.localizedDescription)"
                            }
                        }
                    } label: {
                        Label("Gözlük Uygulamasını Kur / Güncelle", systemImage: "arrow.down.circle")
                    }

                    Button {
                        Task {
                            await glassesManager.stopStreaming()
                        }
                    } label: {
                        Label("Kamera Yayınını Durdur", systemImage: "video.slash")
                    }
                    .disabled(!glassesManager.isStreaming)

                    Button {
                        Task {
                            await glassesManager.capturePhoto()
                        }
                    } label: {
                        Label("Fotoğraf Çek", systemImage: "camera")
                    }
                    .disabled(!glassesManager.isStreaming)
                } header: {
                    Text("Bağlantı ve Kamera Kontrolleri")
                } footer: {
                    Text("Gözlük bağlantısını doğrulamak için kamera kontrollerini kullanabilirsiniz.")
                }
            }

            // Help Section
            Section {
                Link(destination: URL(string: "https://developer.meta.com/docs/wearables")!) {
                    HStack {
                        Text("Meta Wearables Belgeleri")
                        Spacer()
                        Image(systemName: "arrow.up.right.square")
                            .foregroundColor(.secondary)
                    }
                }

                NavigationLink {
                    TroubleshootingView()
                } label: {
                    Text("Sorun Giderme")
                }
            } header: {
                Text("Yardım")
            }
        }
        .navigationTitle("Gözlük")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            "Gözlük Kaydını Kaldır",
            isPresented: $showingUnregisterConfirmation,
            titleVisibility: .visible
        ) {
            Button("Kaydı Kaldır", role: .destructive) {
                Task {
                    await glassesManager.unregister()
                }
            }
            Button("Vazgeç", role: .cancel) {}
        } message: {
            Text("Gözlüğünüzün Nakata Glasses bağlantısı kaldırılacak. Tekrar kullanmak için yeniden kayıt yapmanız gerekir.")
        }
        .alert("Hata", isPresented: .constant(glassesManager.errorMessage != nil)) {
            Button("Tamam") {
                glassesManager.errorMessage = nil
            }
        } message: {
            if let error = glassesManager.errorMessage {
                Text(error)
            }
        }
    }

    // MARK: - Methods

    private func register() {
        isRegistering = true
        errorMessage = nil

        Task {
            do {
                try await glassesManager.register()
                await MainActor.run {
                    isRegistering = false
                }
            } catch let error as RegistrationError {
                await MainActor.run {
                    isRegistering = false
                    errorMessage = error.description
                }
            } catch {
                await MainActor.run {
                    isRegistering = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}

// MARK: - Troubleshooting View

struct TroubleshootingView: View {
    var body: some View {
        List {
            Section("Kayıt ve Kurulum Sorunları") {
                TroubleshootingItem(
                    title: "Meta AI uygulaması açılmıyor",
                    solution: "Meta AI uygulamasının yüklü olduğundan ve hesabınıza giriş yaptığınızdan emin olun."
                )
                TroubleshootingItem(
                    title: "Kayıt başarısız oluyor",
                    solution: "Meta AI uygulaması ayarlarından Geliştirici Modu'nu (Developer Mode) açıp tekrar deneyin."
                )
                TroubleshootingItem(
                    title: "Uygulama Meta AI içinde görünmüyor",
                    solution: "Meta App ID yapılandırmanızın doğru olduğundan emin olun."
                )
            }

            Section("Bağlantı Sorunları") {
                TroubleshootingItem(
                    title: "Cihaz bulunamıyor",
                    solution: "Gözlüğünüzün iPhone ile Bluetooth üzerinden eşleştirildiğinden emin olun."
                )
                TroubleshootingItem(
                    title: "Kamera yayını başlamıyor",
                    solution: "Gözlük kamerasını kullanıyor olabilecek diğer uygulamaları kapatıp tekrar deneyin."
                )
                TroubleshootingItem(
                    title: "Düşük görüntü kalitesi",
                    solution: "Yeterli ışık olduğundan ve Bluetooth/Wi-Fi bağlantısının kararlı olduğundan emin olun."
                )
            }
        }
        .navigationTitle("Sorun Giderme")
        .navigationBarTitleDisplayMode(.inline)
    }
}

struct TroubleshootingItem: View {
    let title: String
    let solution: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.subheadline)
                .fontWeight(.medium)
            Text(solution)
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.vertical, 4)
    }
}

#Preview {
    NavigationStack {
        GlassesSettingsView()
            .environmentObject(GlassesManager.shared)
    }
}
