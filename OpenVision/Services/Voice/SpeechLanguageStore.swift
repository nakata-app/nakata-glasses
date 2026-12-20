// OpenVision - SpeechLanguageStore.swift
// User-selectable speech recognition / TTS language (Turkish by default), with Turkish and
// English wake and stop aliases shared by VoiceCommandService.

import Foundation

enum SpeechLanguageOption: String, CaseIterable, Identifiable {
    case turkish = "tr-TR"
    case english = "en-US"
    case automatic = "auto"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .turkish: return "Türkçe (tr-TR)"
        case .english: return "English (en-US)"
        case .automatic: return "Automatic (Device Language)"
        }
    }
}

final class SpeechLanguageStore: ObservableObject {

    static let shared = SpeechLanguageStore()

    static let defaultsKey = "ov.speechLanguage"
    static let didChangeNotification = Notification.Name("ov.speechLanguageDidChange")

    /// Wake phrases recognized in addition to the user's configured wake word.
    static let wakeAliases = ["ok vision", "hey vision", "ok nakata", "hey nakata", "tamam nakata", "okey vision", "okey nakata", "nakata"]

    /// Stop words (Turkish + English) matched as whole words next to a wake phrase.
    static let stopAliases = ["stop", "dur", "sus", "iptal"]

    private let defaults: UserDefaults

    @Published var option: SpeechLanguageOption {
        didSet {
            guard option != oldValue else { return }
            defaults.set(option.rawValue, forKey: Self.defaultsKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.string(forKey: Self.defaultsKey)
        self.option = stored.flatMap(SpeechLanguageOption.init(rawValue:)) ?? .turkish
    }

    // MARK: - Resolution

    /// "tr-TR" or "en-US" (or the device's language when it is neither, normalized to BCP-47).
    var resolvedLocaleIdentifier: String {
        Self.resolve(option: option, preferredLanguages: Locale.preferredLanguages)
    }

    var resolvedLocale: Locale { Locale(identifier: resolvedLocaleIdentifier) }

    /// "tr", "en", ...
    var languageCodePrefix: String {
        String(resolvedLocaleIdentifier.split(separator: "-").first ?? "tr").lowercased()
    }

    static func resolve(option: SpeechLanguageOption, preferredLanguages: [String]) -> String {
        switch option {
        case .turkish: return "tr-TR"
        case .english: return "en-US"
        case .automatic:
            guard let first = preferredLanguages.first else { return "tr-TR" }
            let normalized = first.replacingOccurrences(of: "_", with: "-")
            let parts = normalized.split(separator: "-").map(String.init)
            guard let language = parts.first?.lowercased(), !language.isEmpty else { return "tr-TR" }
            if language == "tr" { return "tr-TR" }
            if let region = parts.last(where: { $0.count == 2 && $0 == $0.uppercased() && $0 != parts.first }) {
                return "\(language)-\(region)"
            }
            return language == "en" ? "en-US" : "\(language)-\(language.uppercased())"
        }
    }

    // MARK: - Phrase helpers

    /// True when `text` contains a wake alias (user wake word excluded — callers check it too).
    static func containsWakeAlias(_ text: String) -> Bool {
        let lower = text.lowercased()
        return wakeAliases.contains { lower.contains($0) }
    }

    /// True when `text` contains a stop alias as a whole word ("dur" must not match "durum").
    static func containsStopAlias(_ text: String) -> Bool {
        let tokens = text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
        return tokens.contains { stopAliases.contains($0) }
    }
}
