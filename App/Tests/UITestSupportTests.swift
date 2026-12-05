import XCTest
import Foundation

#if DEBUG
final class UITestSupportTests: XCTestCase {
    func environment(_ scenario: String = "success") throws -> UITestEnvironment {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("MacTranslatorUITest-"+UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return try UITestEnvironment(root: root,scenario: scenario,testCase: name)
    }
    func testTestModeFailsClosedWithoutSafeTemporaryRoot() throws {
        XCTAssertNil(try UITestEnvironment.fromArguments(["app"]))
        XCTAssertThrowsError(try UITestEnvironment.fromArguments(["app","-UITestMode"]))
        XCTAssertThrowsError(try UITestEnvironment(root: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/com.cwz.mac-translator")))
        let value = try environment()
        let manifest = try JSONSerialization.jsonObject(with: Data(contentsOf: value.root.appendingPathComponent("launch.json"))) as! [String: Any]
        XCTAssertEqual(manifest["application_identity"] as? String,"regular")
        XCTAssertEqual(manifest["production_identity"] as? String,"accessory")
        XCTAssertEqual(manifest["keychain"] as? String,"disabled")
    }
    #if APP_STORE
    @MainActor
    #endif
    func testFakeStreamNoPrewarmAndRequestCounting() async throws {
        let value = try environment(), transport = UITestTransport(environment: value), engine = DeepSeekEngine(transport: transport)
        engine.prewarm()
        var text = "", pieces = 0
        for try await piece in engine.stream(messages: TranslationPrompt.messages("A fixed test sentence.",direction: .toChinese),key: "ui-test-placeholder") { text += piece; pieces += 1 }
        XCTAssertEqual(text,UITestTransport.output); XCTAssertEqual(pieces,3)
        let snapshot = try JSONSerialization.jsonObject(with: Data(contentsOf: value.root.appendingPathComponent("transport.json"))) as! [String: Any]
        XCTAssertEqual(snapshot["requests"] as? Int,1)
        XCTAssertEqual(snapshot["real_network_requests"] as? Int,0)
        XCTAssertEqual(snapshot["prewarm_requests"] as? Int,0)
    }
    func testFakeFailureThenRetryAndTimeout() async throws {
        let value = try environment("retry"), transport = UITestTransport(environment: value), engine = DeepSeekEngine(transport: transport)
        do {
            for try await _ in engine.stream(messages: [],key: "ui-test-placeholder") {}
            XCTFail("First simulated request must fail")
        } catch { XCTAssertEqual(error as? DeepSeekFailure,.http(503)) }
        var text = ""
        for try await piece in engine.stream(messages: [],key: "ui-test-placeholder") { text += piece }
        XCTAssertEqual(text,UITestTransport.output)
        let timed = try environment("timeout")
        do {
            for try await _ in DeepSeekEngine(transport: UITestTransport(environment: timed),firstTimeout: 0.03).stream(messages: [],key: "ui-test-placeholder") {}
            XCTFail("Simulated empty stream must time out")
        } catch { XCTAssertEqual(error as? DeepSeekFailure,.firstTimeout) }
    }
}
#endif
