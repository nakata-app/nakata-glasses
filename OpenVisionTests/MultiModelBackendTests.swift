// OpenVision - MultiModelBackendTests.swift
// Default backend, reasoning-model token rules, URL normalization, keyless configs, the Claude tool
// schema, Nakata response decoding, and spoken model switching.

import XCTest
@testable import OpenVision

final class MultiModelBackendTests: XCTestCase {

    func testGeminiNeonIsTheDefaultAndFirstBackend() {
        XCTAssertEqual(AppSettings().aiBackend, .neon)
        XCTAssertEqual(AppSettings().neonModel, "gemini-4-neon-medium")
        XCTAssertEqual(AIBackendType.allCases.first, .neon)
    }

    func testLiveDelivery() {
        let request = LiveDelivery.chatRequest(item: "audio1", tag: "turn1")
        XCTAssertTrue(JSONSerialization.isValidJSONObject(request))
        let response = request["response"] as? [String: Any]
        XCTAssertEqual((response?["input"] as? [[String: String]])?.first?["id"], "audio1")
        let config = LiveDelivery.turnDetection(fallback: false)
        XCTAssertEqual(config["type"] as? String, "semantic_vad")
        XCTAssertNil(config["silence_duration_ms"])
        for fallback in [true, false] {
            let vad = LiveDelivery.turnDetection(fallback: fallback)
            XCTAssertEqual(vad["create_response"] as? Bool, false)
            XCTAssertEqual(vad["interrupt_response"] as? Bool, false)
            XCTAssertTrue(JSONSerialization.isValidJSONObject(vad))
        }
        XCTAssertTrue(LiveDelivery.rejectsSemanticVAD(["error": ["param": "session.audio.input.turn_detection.type"]]))
        XCTAssertFalse(LiveDelivery.rejectsSemanticVAD(["error": ["message": "quota"]]))
        XCTAssertTrue(LiveDelivery.instructions(for: "Saat 14.30.").hasSuffix("Saat 14.30."))
    }

    func testSpeechKeepsImportantThirdSentence() {
        let answer = "Notu oluşturdum. Takvime erişemedim. Hatırlatıcı kurulmadı."
        XCTAssertEqual(OpenAIRealtimeService.cleanForVerbatimSpeech(answer), answer)
    }

    func testInterruptedSpeechRejectsLateAudio() {
        var audio = SpeechPlayback()
        let old = audio.begin()
        audio.bind("a", tag: old)
        XCTAssertTrue(audio.accepts("a"))
        audio.reset()
        XCTAssertFalse(audio.accepts("a"))
        let next = audio.begin()
        audio.bind("b", tag: next)
        audio.bind("a", tag: old)
        XCTAssertTrue(audio.accepts("b"))
        XCTAssertFalse(audio.accepts("a"))
    }

    func testReasoningModelsUseMaxCompletionTokens() {
        for model in ["gpt-6-astra", "gpt-5.6-luna", "o3-mini", "openai/gpt-6-astra"] {
            XCTAssertTrue(CloudChat.isReasoningModel(model), model)
        }
        for model in ["gpt-4o-mini", "llama3.2-vision", "claude-sonnet-5-5"] {
            XCTAssertFalse(CloudChat.isReasoningModel(model), model)
        }
    }

    func testBackendURLNormalization() {
        XCTAssertEqual(BackendURL.root(from: "100.64.0.2:8788")?.absoluteString, "http://100.64.0.2:8788")
        XCTAssertEqual(BackendURL.root(from: "http://mac.local:11434/v1/")?.absoluteString, "http://mac.local:11434")
        XCTAssertEqual(BackendURL.root(from: "https://h.example/v1/chat/completions")?.absoluteString, "https://h.example")
        XCTAssertNil(BackendURL.root(from: "  "))
        XCTAssertNil(BackendURL.root(from: "ftp://host"))
    }

    func testKeylessConfigurationRules() {
        var settings = AppSettings()
        settings.ollamaBaseURL = "http://100.64.0.2:11434"
        settings.ollamaModel = "gemma4:latest"
        XCTAssertTrue(settings.isOllamaConfigured, "Ollama works without a key")

        settings.neonBridgeURL = "http://100.64.0.2:8788"
        XCTAssertTrue(settings.isNeonConfigured, "the bridge token is optional")

        settings.openAIAuthMode = .apiKey
        settings.openAIAPIKey = ""
        settings.openAIBaseURL = "https://api.openai.com/v1"
        XCTAssertFalse(settings.isOpenAIConfigured)
        settings.openAIBaseURL = "http://100.64.0.2:8000/v1"
        XCTAssertTrue(settings.isOpenAIConfigured, "a custom gateway works without a key")

        settings.nakataServerURL = "http://100.64.0.2:8787"
        XCTAssertFalse(settings.isNakataConfigured, "the gateway needs its token")
        settings.nakataAuthToken = "t"
        XCTAssertTrue(settings.isNakataConfigured)
    }

    func testClaudeToolSchemaConversion() {
        let specs: [[String: Any]] = [[
            "type": "function",
            "function": [
                "name": "web_search", "description": "Search the web",
                "parameters": ["type": "object", "properties": ["query": ["type": "string"]], "required": ["query"]],
            ],
        ]]
        let tools = ClaudeService.anthropicTools(from: specs)
        XCTAssertEqual(tools.count, 1)
        XCTAssertEqual(tools[0]["name"] as? String, "web_search")
        XCTAssertEqual(tools[0]["description"] as? String, "Search the web")
        XCTAssertEqual((tools[0]["input_schema"] as? [String: Any])?["type"] as? String, "object")
    }

    func testClaudeReplyTextIgnoresToolBlocks() {
        let json = #"{"content":[{"type":"text","text":"Merhaba "},{"type":"tool_use","id":"1","name":"x","input":{}},{"type":"text","text":"dünya"}]}"#
        let blocks = ClaudeService.contentBlocks(from: Data(json.utf8))
        XCTAssertEqual(blocks.count, 3)
        XCTAssertEqual(ClaudeService.text(from: blocks), "Merhaba dünya")
    }

    func testNakataResponseDecoding() throws {
        let ok = Data(#"{"ok":true,"result":" Done. ","sessionId":"s","profile":"default","cached":false}"#.utf8)
        XCTAssertEqual(try NakataService.decodeReply(ok, status: 200), "Done.")

        let failed = Data(#"{"ok":false,"error":"runner crashed"}"#.utf8)
        XCTAssertThrowsError(try NakataService.decodeReply(failed, status: 502))
        XCTAssertThrowsError(try NakataService.decodeReply(Data(#"{"error":"unauthorized"}"#.utf8), status: 401))

        let body = NakataService.requestBody(text: "hi", conversationId: "c", requestId: "r", profile: "default")
        XCTAssertEqual(body["conversation_id"] as? String, "c")
        XCTAssertEqual(body["profile"] as? String, "default")
    }

    func testOllamaAndNeonModelListParsing() {
        let tags = Data(#"{"models":[{"name":"gemma4:latest"},{"name":"qwen2.5vl:7b"}]}"#.utf8)
        XCTAssertEqual(OllamaService.parseTags(tags), ["gemma4:latest", "qwen2.5vl:7b"])
        let models = Data(#"{"object":"list","data":[{"id":"gemini-4-neon-low"},{"id":"gemini-helium"}]}"#.utf8)
        XCTAssertEqual(NeonService.parseModelIDs(models), ["gemini-4-neon-low", "gemini-helium"])
    }

    func testSpokenModelSwitching() {
        XCTAssertEqual(ModelSwitchCommand.parse("neon'a geç")?.backend, .neon)
        XCTAssertEqual(ModelSwitchCommand.parse("neon'a geç")?.model, "gemini-4-neon-medium")
        XCTAssertEqual(ModelSwitchCommand.parse("Neon High'a geç")?.model, "gemini-4-neon-high")
        XCTAssertEqual(ModelSwitchCommand.parse("switch to neon high")?.model, "gemini-4-neon-high")
        XCTAssertEqual(ModelSwitchCommand.parse("claude'a geç")?.backend, .claude)
        XCTAssertEqual(ModelSwitchCommand.parse("ollama'ya geç")?.backend, .ollama)
        XCTAssertEqual(ModelSwitchCommand.parse("nakata'ya geç")?.backend, .nakata)
        XCTAssertEqual(ModelSwitchCommand.parse("astra'ya geç")?.backend, .openAI)
        XCTAssertEqual(ModelSwitchCommand.parse("astra'ya geç")?.model, "gpt-6-astra")
        XCTAssertEqual(ModelSwitchCommand.parse("switch to gemini")?.backend, .geminiLive)
        XCTAssertNil(ModelSwitchCommand.parse("bugün hava nasıl"))
        XCTAssertNil(ModelSwitchCommand.parse("neon nedir"), "mentioning a model is not a switch request")
        XCTAssertNil(ModelSwitchCommand.parse("can you explain how to switch from claude to something else in this long sentence about models"))
    }
}
