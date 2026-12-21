// OpenVision - CapturePhotoTool.swift
// Captures a photo from the Ray-Ban Meta Gen 3 glasses stream, optionally saves it to iPhone
// Photos (like "Hey Meta, take a photo"), and feeds it to the vision brain if the user asked a
// visual question about what's in front of them.

import Foundation
import Photos
import UIKit

struct CapturePhotoTool: NativeTool {
    let name = "capture_photo"
    let description = """
    Capture a high-resolution photo from the user's Ray-Ban smart glasses camera. \
    Set save_to_photos: true when the user explicitly asks to take/save a photo ('fotoğraf çek', 'bunu kaydet'); \
    set save_to_photos: false and pass 'question' when the user only asks what they are looking at ('karşımda ne var', 'önümde ne yazıyor', 'şuna bir bak', 'bu ne').
    """

    var parametersSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "save_to_photos": [
                    "type": "boolean",
                    "description": "True to save the photo to iPhone Photos (default true for 'fotoğraf çek', false for pure visual questions)."
                ],
                "question": [
                    "type": "string",
                    "description": "Optional visual question to answer from the captured photo (e.g. 'Karşımda ne var ve ne yazıyor?')."
                ]
            ]
        ]
    }

    func execute(args: [String: Any]) async throws -> String {
        let question = ((args["question"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let saveToPhotos = (args["save_to_photos"] as? Bool) ?? question.isEmpty

        let isRegistered = await MainActor.run { GlassesManager.shared.isRegistered }
        guard isRegistered else {
            return "Gözlük kamerası henüz Meta AI Developer Mode ile eşleştirilmemiş; Ayarlar, Gözlük menüsünden bir kez Register App yapınca gözlük kamerasını kullanabilirim."
        }

        let wasStreaming = await MainActor.run { GlassesManager.shared.isStreaming }
        let existingLiveFrame = await MainActor.run { GlassesManager.shared.lastFrame }
        await MainActor.run {
            GlassesManager.shared.lastPhotoData = nil
            if !wasStreaming {
                GlassesManager.shared.lastFrame = nil
            }
        }

        // Fast path when continuous camera ("Sabit Kamera") is already open and the user only asked
        // a visual question without saving a 12MP photo to the roll: answer instantly from live view.
        if wasStreaming, !saveToPhotos, let liveImage = existingLiveFrame,
           let liveJPEG = liveImage.jpegData(compressionQuality: 0.85) {
            await MainActor.run {
                OpenAIRealtimeService.shared.sendVideoFrame(imageData: liveJPEG)
            }
            if !question.isEmpty {
                return await Self.describeImageWithFallback(jpeg: liveJPEG, question: question)
            }
            return "Canlı kamera görüntüsü alındı."
        }

        if !wasStreaming {
            await GlassesManager.shared.startStreaming()
        }

        // Wait briefly for the momentary Wi-Fi camera stream to become ready, then trigger real high-res JPEG capture.
        for _ in 0..<22 {
            let ready = await MainActor.run { GlassesManager.shared.isStreaming && GlassesManager.shared.lastFrame != nil }
            if ready { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        await GlassesManager.shared.capturePhoto()

        var highResJPEG: Data?
        for _ in 0..<25 {
            if let data = await MainActor.run(body: { GlassesManager.shared.lastPhotoData }) {
                highResJPEG = data
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        let fallbackFrame = await MainActor.run { GlassesManager.shared.lastFrame }

        if !wasStreaming {
            await GlassesManager.shared.stopStreaming()
        }

        let finalJPEG: Data? = highResJPEG ?? fallbackFrame?.jpegData(compressionQuality: 0.88)
        let finalImage: UIImage? = (highResJPEG.flatMap { UIImage(data: $0) }) ?? fallbackFrame

        guard let jpeg = finalJPEG, let image = finalImage else {
            return "Gözlük kamerasından görüntü alınamadı, gözlüğün açık olduğundan emin olup tekrar dene."
        }

        await MainActor.run {
            OpenAIRealtimeService.shared.sendVideoFrame(imageData: jpeg)
        }

        var savedNote = ""
        if saveToPhotos {
            let saved = await Self.saveImageToPhotoLibrary(image)
            savedNote = saved ? "Fotoğraf çekildi ve iPhone galerisine kaydedildi." : "Fotoğraf çekildi ama galeri izni kapalı."
        }

        if !question.isEmpty {
            let analysis = await Self.describeImageWithFallback(jpeg: jpeg, question: question)
            if !analysis.isEmpty {
                return savedNote.isEmpty ? analysis : "\(savedNote) \(analysis)"
            }
        }

        return savedNote.isEmpty ? "Fotoğraf çekildi." : savedNote
    }

    private static func saveImageToPhotoLibrary(_ image: UIImage) async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { return false }
        return await withCheckedContinuation { cont in
            PHPhotoLibrary.shared().performChanges({
                PHAssetChangeRequest.creationRequestForAsset(from: image)
            }) { success, _ in
                cont.resume(returning: success)
            }
        }
    }

    @MainActor
    private static func describeImageWithFallback(jpeg: Data, question: String) async -> String {
        let settings = SettingsManager.shared.settings
        let visionSystem = "Gözlük kamerasından çekilen fotoğrafı kullanıcının sorusuna göre 1-2 kısa, net, doğal Türkçe cümlede, emojisiz ve markdown'sız anlat."

        if settings.aiBackend != .neon,
           let url = URL(string: "\(settings.openAIBaseURL)/chat/completions"),
           !settings.openAIAPIKey.isEmpty {
            let apiKey = settings.openAIAPIKey
            if let reply = try? await CloudChat.chatCompletionsReply(
                text: question,
                imageData: jpeg,
                model: settings.openAIModel,
                label: "Vision",
                system: visionSystem,
                offerTools: false,
                maxTokens: 300,
                send: { body in
                    var req = URLRequest(url: url)
                    req.httpMethod = "POST"
                    req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
                    req.httpBody = body
                    req.timeoutInterval = 25
                    return try await CloudChat.dataWithRetry(for: req)
                }
            ), !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return reply
            }
        }

        // $0 free OAuth multimodal fallback on Mac mini Neon bridge (`gemini-4-neon-low`).
        let roots = await MacBridgeResolver.shared.orderedRoots(preferred: settings.neonBridgeURL)
        let headers = BackendHTTP.bearer(settings.neonAuthToken)
        let neonModel = settings.neonModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? "gemini-4-neon-low" : settings.neonModel
        for root in roots {
            let url = root.appendingPathComponent("v1/chat/completions")
            if let reply = try? await CloudChat.chatCompletionsReply(
                text: question,
                imageData: jpeg,
                model: neonModel,
                label: "Neon Vision",
                system: visionSystem,
                offerTools: false,
                maxTokens: nil,
                send: { body in
                    try await BackendHTTP.post(url, body: body, headers: headers, timeout: 45)
                }
            ), !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return reply
            }
        }
        return ""
    }
}
