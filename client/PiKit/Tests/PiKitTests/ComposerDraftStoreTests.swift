import XCTest
@testable import PiKit

final class ComposerDraftStoreTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suite = ""

    override func setUp() {
        super.setUp()
        suite = "pi.draft.tests.\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suite)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suite)
        defaults = nil
        super.tearDown()
    }

    func testSaveLoadClearRoundTrip() {
        ComposerDraftStore.save("hello draft", sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s1", defaults: defaults), "hello draft")
        ComposerDraftStore.clear(sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s1", defaults: defaults), "")
    }

    func testWhitespaceDraftRemovesKey() {
        ComposerDraftStore.save("keep me", sessionId: "s1", defaults: defaults)
        ComposerDraftStore.save("   \n\t ", sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s1", defaults: defaults), "")
    }

    func testSessionsAreIsolated() {
        ComposerDraftStore.save("first", sessionId: "s1", defaults: defaults)
        ComposerDraftStore.save("second", sessionId: "s2", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s1", defaults: defaults), "first")
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s2", defaults: defaults), "second")
        ComposerDraftStore.clear(sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s2", defaults: defaults), "second")
    }

    func testOverlongDraftIsClipped() {
        let long = String(repeating: "a", count: ComposerDraftStore.maxLength + 500)
        ComposerDraftStore.save(long, sessionId: "s1", defaults: defaults)
        XCTAssertEqual(
            ComposerDraftStore.load(sessionId: "s1", defaults: defaults).count,
            ComposerDraftStore.maxLength
        )
    }

    func testEmptySessionIdIsIgnored() {
        ComposerDraftStore.save("x", sessionId: "  ", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "", defaults: defaults), "")
        XCTAssertNil(defaults.string(forKey: "pi.composerDraft."))
    }

    func testSkillDraftRoundTripAndClear() {
        ComposerDraftStore.saveSkill("brainstorming", sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s1", defaults: defaults), "brainstorming")
        ComposerDraftStore.save("keep text", sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s1", defaults: defaults), "brainstorming")
        ComposerDraftStore.saveSkill("  ", sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s1", defaults: defaults), "")
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s1", defaults: defaults), "keep text")
        ComposerDraftStore.saveSkill("code-reviewer", sessionId: "s1", defaults: defaults)
        ComposerDraftStore.clear(sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s1", defaults: defaults), "")
        XCTAssertEqual(ComposerDraftStore.load(sessionId: "s1", defaults: defaults), "")
    }

    func testSkillDraftIsClippedAndSessionScoped() {
        let long = String(repeating: "x", count: ComposerDraftStore.maxSkillLength + 20)
        ComposerDraftStore.saveSkill(long, sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s1", defaults: defaults).count,
                       ComposerDraftStore.maxSkillLength)
        ComposerDraftStore.saveSkill("brainstorming", sessionId: "s2", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s2", defaults: defaults), "brainstorming")
        ComposerDraftStore.clearSkill(sessionId: "s1", defaults: defaults)
        XCTAssertEqual(ComposerDraftStore.loadSkill(sessionId: "s2", defaults: defaults), "brainstorming")
    }
}
