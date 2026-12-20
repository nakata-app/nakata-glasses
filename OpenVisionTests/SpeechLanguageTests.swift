// OpenVision - SpeechLanguageTests.swift
// Locale resolution and Turkish/English wake + stop alias matching.

import XCTest
@testable import OpenVision

final class SpeechLanguageTests: XCTestCase {

    func testFixedOptionsResolveToTheirLocale() {
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .turkish, preferredLanguages: ["en-US"]), "tr-TR")
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .english, preferredLanguages: ["tr-TR"]), "en-US")
    }

    func testAutomaticFollowsDeviceLanguage() {
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .automatic, preferredLanguages: ["tr-TR"]), "tr-TR")
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .automatic, preferredLanguages: ["tr"]), "tr-TR")
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .automatic, preferredLanguages: ["en"]), "en-US")
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .automatic, preferredLanguages: ["de-DE"]), "de-DE")
        XCTAssertEqual(SpeechLanguageStore.resolve(option: .automatic, preferredLanguages: []), "tr-TR")
    }

    func testDefaultIsTurkishAndChangesPersistAndNotify() {
        let suite = UserDefaults(suiteName: "SpeechLanguageTests-\(UUID().uuidString)")!
        let store = SpeechLanguageStore(defaults: suite)
        XCTAssertEqual(store.option, .turkish)
        XCTAssertEqual(store.resolvedLocaleIdentifier, "tr-TR")
        XCTAssertEqual(store.languageCodePrefix, "tr")

        let notified = expectation(forNotification: SpeechLanguageStore.didChangeNotification, object: nil)
        store.option = .english
        wait(for: [notified], timeout: 1)
        XCTAssertEqual(suite.string(forKey: SpeechLanguageStore.defaultsKey), "en-US")
        XCTAssertEqual(SpeechLanguageStore(defaults: suite).option, .english)
    }

    func testWakeAliasesCoverTurkishAndEnglish() {
        for phrase in ["ok vision what is this", "Hey Nakata bak", "tamam nakata dur", "OK NAKATA"] {
            XCTAssertTrue(SpeechLanguageStore.containsWakeAlias(phrase), phrase)
        }
        XCTAssertFalse(SpeechLanguageStore.containsWakeAlias("merhaba nasılsın"))
    }

    func testStopAliasesMatchWholeWordsOnly() {
        for phrase in ["tamam nakata dur", "ok vision stop", "sus", "iptal et"] {
            XCTAssertTrue(SpeechLanguageStore.containsStopAlias(phrase), phrase)
        }
        XCTAssertFalse(SpeechLanguageStore.containsStopAlias("bu bir durum raporu"))
    }
}
