import AppKit
import Testing

@testable import Arbor

@MainActor
struct WelcomeSizeTests {
    @Test func theWelcomeKeepsItsSize() throws {
        let welcome = WelcomeCoordinator()
        welcome.show()
        let window = try #require(welcome.windowForTesting)
        defer { window.close() }
        window.layoutIfNeeded()
        window.displayIfNeeded()
        let size = window.contentRect(forFrameRect: window.frame).size
        #expect(size == NSSize(width: 780, height: 440))
    }
}
