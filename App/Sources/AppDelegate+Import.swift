import AppKit
import UniformTypeIdentifiers

/// Dock drops, Finder double-clicks of foreign formats and File ▸ Import…
/// (F-IO, F-INT-5). Kept in an extension so the AppDelegate class body
/// stays under swiftlint's `type_body_length` limit.
extension AppDelegate {
    /// Dock drops and Finder double-clicks of foreign formats
    /// (`.opml`, `.md`, `.txt`, `.mm`, `.xmind`, `.mindnode`): each opens
    /// as a NEW untitled Arbor document (never overwriting the source);
    /// an importer failure becomes a sheet on the key window with the
    /// importer's own message. Declared as handled here so AppKit's
    /// default document-controller routing (which would hand the file to
    /// `MapDocument.read` without the untitling bookkeeping below) is
    /// replaced by the explicit import path. F-INT-5: `x-arbor://` links
    /// (open/new/add/study) route to automation; malformed links surface
    /// a readable alert, never a crash.
    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if !url.isFileURL {
                AutomationRouter.shared.open(url)
                continue
            }
            // F-STY-5: .arbortheme files install into the themes
            // folder instead of opening as documents.
            if url.pathExtension.lowercased() == ThemeCatalog.themeFileExtension {
                installTheme(at: url)
                continue
            }
            do {
                _ = try DocumentImporter.openForeignDocument(at: url)
            } catch {
                DocumentImporter.presentImportError(error, for: NSApp.keyWindow)
            }
        }
    }

    /// File ▸ Import… (F-IO): pick foreign files, open each as a new
    /// untitled Arbor document.
    @objc func importAction(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = DocumentImporter.importableFormats.compactMap { format in
            UTType(format.utTypeIdentifier)
        }
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        for url in panel.urls {
            do {
                _ = try DocumentImporter.openForeignDocument(at: url)
            } catch {
                DocumentImporter.presentImportError(error, for: panel.sheetParent ?? NSApp.keyWindow)
            }
        }
    }
}
