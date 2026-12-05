import Foundation
import MapAutomation

/// Persisted automation settings (Settings ▸ Integrations, SPEC §5.20).
/// The MCP edit policy file is written here (the helper reads it from its
/// side of the same path — ADR-0030); the inbox document is a
/// security-scoped bookmark (the sandbox keeps access across launches).
enum AutomationSettings {
    static let inboxBookmarkKey = "ArborAutomationInboxBookmark"
    /// A plain path fallback beside the bookmark (a bookmark can fail to
    /// mint or resolve — a moved inbox must still be usable, and hosted
    /// tests have no user-selected scope to bookmark).
    static let inboxPathKey = "ArborAutomationInboxPath"

    static var stateDirectory: URL {
        AutomationPaths.appStateDirectory()
    }

    /// Whether MCP edits are currently allowed. Missing/corrupt file =
    /// read-only (fail closed, SPEC §12).
    static var mcpEditsAllowed: Bool {
        MCPEditPolicy.load(directory: stateDirectory).allowEdits
    }

    static func setMCPEditsAllowed(_ allowed: Bool) {
        try? MCPEditPolicy.save(MCPEditPolicy.Settings(allowEdits: allowed), directory: stateDirectory)
    }

    // MARK: inbox document (F-INT-6 "Add Selection to Arbor Inbox")

    /// The configured inbox document, resolving its security-scoped
    /// bookmark (stale bookmarks refresh). Falls back to the stored path
    /// when no bookmark resolves. `nil` when none is configured or the
    /// file has moved away entirely.
    @discardableResult
    static func inboxURL() -> URL? {
        let defaults = UserDefaults.standard
        if let data = defaults.data(forKey: inboxBookmarkKey) {
            if let resolved = resolve(data, options: [.withSecurityScope]) {
                if resolved.stale, let refreshed = try? resolved.url.bookmarkData(options: .withSecurityScope) {
                    defaults.set(refreshed, forKey: inboxBookmarkKey)
                }
                return resolved.url
            }
            if let resolved = resolve(data, options: []) {
                return resolved.url
            }
        }
        guard let path = defaults.string(forKey: inboxPathKey), !path.isEmpty else {
            return nil
        }
        let url = URL(fileURLWithPath: path)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    static func setInbox(url: URL) {
        let defaults = UserDefaults.standard
        if let data = try? url.bookmarkData(options: .withSecurityScope) {
            defaults.set(data, forKey: inboxBookmarkKey)
        } else if let data = try? url.bookmarkData() {
            defaults.set(data, forKey: inboxBookmarkKey)
        }
        defaults.set(url.path, forKey: inboxPathKey)
    }

    static func clearInbox() {
        UserDefaults.standard.removeObject(forKey: inboxBookmarkKey)
        UserDefaults.standard.removeObject(forKey: inboxPathKey)
    }

    /// One bookmark resolution with its staleness flag (nil when the
    /// bookmark no longer resolves).
    private static func resolve(
        _ data: Data, options: URL.BookmarkResolutionOptions
    ) -> (url: URL, stale: Bool)? {
        var stale = false
        guard
            let url = try? URL(
                resolvingBookmarkData: data, options: options, relativeTo: nil,
                bookmarkDataIsStale: &stale)
        else { return nil }
        return (url, stale)
    }

    // MARK: MCP client config snippets (F-INT-4)

    /// The bundled helper's absolute path inside the app bundle.
    static var helperPath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/arbor-mcp").path
    }

    /// The `mcpServers` JSON snippet Claude Desktop's config wants, with
    /// this install's absolute helper path.
    static func claudeDesktopConfig() -> String {
        let command = JSONValue.string(helperPath)
        let payload = JSONValue.object([
            (
                "mcpServers",
                .object([
                    ("arbor", .object([("command", command), ("args", .array([])), ("env", .object([:]))]))
                ])
            )
        ])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = (try? encoder.encode(payload)) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// The `claude mcp add` command line for Claude Code, pointing at the
    /// same helper.
    static func claudeCodeCommand() -> String {
        "claude mcp add arbor -- '\(helperPath)'"
    }
}
