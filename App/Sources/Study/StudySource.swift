import AppKit
import Foundation
import MapAutomation
import MapCore
import MapLibrary
import MapStudy

/// What the dashboard needs from one map: its cards' state and the log of
/// past reviews.
struct StudySource: Sendable {
    let name: String
    let model: MapModel
    let reviews: [ReviewLog]

    @MainActor init(_ document: MapDocument) {
        name = document.displayName ?? "Untitled"
        model = document.model
        reviews = document.reviewLog
    }

    init?(fileAt url: URL) {
        guard let contents = try? HeadlessMapEditor.read(at: url) else { return nil }
        name = url.deletingPathExtension().lastPathComponent
        model = contents.model
        reviews = (try? HeadlessMapEditor.readReviews(at: url)) ?? []
    }

    /// The maps open right now, unsaved ones too.
    @MainActor static var open: [StudySource] { AppMapDirectory.openDocuments.map(StudySource.init) }

    /// Every map the app knows: open ones first, then the library's
    /// folders and the recent files, read off the main thread. A map
    /// counts once, however many copies of it there are.
    @MainActor static func everywhere() async -> [StudySource] {
        let library = ExternalLinkRouter.shared.library as? LibraryCoordinator
        let indexed = (try? await library?.service.database.allEntries()) ?? []
        let open = open
        let openPaths = Set(AppMapDirectory.openDocuments.compactMap { $0.fileURL?.standardizedFileURL.path })
        var seen = openPaths
        let files = (indexed.map { URL(fileURLWithPath: $0.path) } + NSDocumentController.shared.recentDocumentURLs)
            .filter { seen.insert($0.standardizedFileURL.path).inserted }
        let read = await Task.detached(priority: .userInitiated) { files.compactMap(StudySource.init(fileAt:)) }.value
        var maps = Set<String>()
        return (open + read).filter { maps.insert($0.model.docID).inserted }
    }
}
