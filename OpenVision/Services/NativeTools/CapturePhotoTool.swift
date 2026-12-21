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
    Take a photo from the user's Ray-Ban smart glasses camera, optionally save it to the iPhone Photos library (save_to_photos: true, default true when user says 'fotoğraf çek'), \
    and optionally analyze/describe what is in front of the user (question). Call this whenever the user says 'fotoğraf çek', 'bunu kaydet', 'karşımda ne var', 'önümde ne yazıyor', or 'şuna bir bak'.
    """

    var parametersSchema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "save_to_photos": [
                    "type": "boolean",
                    "description": "True to save the captured photo into the iPhone Photos library."
                ],
                "question": [
                    "type": "string",
                    "description": "Optional visual question to answer from the captured photo (e.g. 'Karşımda ne var ve ne yazıyor?')."
                ]
            ]
        ]
    }

    func execute(args: [String: Any]) async throws -> String {
        let saveToPhotos = (args["save_to_photos"] as? Bool) ?? true
        let question = ((args["question"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let isRegistered = await MainActor.run { GlassesManager.shared.isRegistered }
        guard isRegistered else {
            return "Gözlük kamerası henüz Meta AI Developer Mode ile eşleştirilmemiş; Ayarlar, Gözlük menüsünden bir kez Register App yapınca gözlük kamerasından fotoğraf çekebilirim."
        }

        let wasStreaming = await MainActor.run { GlassesManager.shared.isStreaming }
        if !wasStreaming {
            await GlassesManager.shared.startStreaming()
        }

        await MainActor.run { GlassesManager.shared.lastFrame = nil }
        var capturedImage: UIImage?
        for _ in 0..<28 {
            if let img = await MainActor.run(body: { GlassesManager.shared.lastFrame }) {
                capturedImage = img
                break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        if !wasStreaming {
            await GlassesManager.shared.stopStreaming()
        }

        guard let image = capturedImage, let jpeg = image.jpegData(compressionQuality: 0.85) else {
            return "Gözlük kamerasından kare alınamadı, gözlüğün açık olduğundan emin olup tekrar dene."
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
            if let analysis = try? await Self.describeImage(jpeg: jpeg, question: question) {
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
    private static func describeImage(jpeg: Data, question: String) async throws -> String {
        let settings = SettingsManager.shared.settings
        guard let url = URL(string: "\(settings.openAIBaseURL)/chat/completions"),
              !settings.openAIAPIKey.isEmpty else {
            return ""
        }
        let apiKey = settings.openAIAPIKey
        return try await CloudChat.chatCompletionsReply(
            text: question,
            imageData: jpeg,
            model: settings.openAIModel,
            label: "Vision",
            system: "Gözlük kamerasından çekilen fotoğrafı 1-2 kısa, doğal Türkçe cümlede, emojisiz ve markdown'sız anlat.",
            offerTools: false,
            maxTokens: 300
        ) { body in
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
            req.httpBody = body
            req.timeoutInterval = 30
            return try await CloudChat.dataWithRetry(for: req)
        }
    }
}
