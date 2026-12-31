import AppKit

/// File ▸ Open Recent. AppKit only fills this menu when it comes from a
/// nib; the app's menus are built in code, so it is filled here.
@MainActor
final class RecentDocumentsMenu: NSObject, NSMenuDelegate {
    static let shared = RecentDocumentsMenu()

    func makeItem() -> NSMenuItem {
        let menu = NSMenu(title: "Open Recent")
        menu.delegate = self
        let item = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        fill(menu, with: NSDocumentController.shared.recentDocumentURLs)
    }

    func fill(_ menu: NSMenu, with urls: [URL]) {
        menu.removeAllItems()
        let names = urls.map { FileManager.default.displayName(atPath: $0.path) }
        for (url, name) in zip(urls, names) {
            // Two files of one name are told apart by their folder.
            let isShared = names.count { $0 == name } > 1
            let folder = url.deletingLastPathComponent().lastPathComponent
            let item = NSMenuItem(
                title: isShared ? "\(name) — \(folder)" : name,
                action: #selector(openRecent(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = url
            let icon = NSWorkspace.shared.icon(forFile: url.path)
            icon.size = NSSize(width: 16, height: 16)
            item.image = icon
            menu.addItem(item)
        }
        if !urls.isEmpty { menu.addItem(.separator()) }
        // Disabled by AppKit's own validation while the list is empty.
        menu.addItem(
            withTitle: "Clear Menu", action: #selector(NSDocumentController.clearRecentDocuments(_:)),
            keyEquivalent: "")
    }

    @objc private func openRecent(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, error in
            if let error { NSApp.presentError(error) }
        }
    }
}
