import AppKit
import CoreGraphics
import MapCore
import UniformTypeIdentifiers

/// The text format a drop declared on the pasteboard. `.auto` means the
/// host should let `PasteboardParser` detect it from the content.
public enum CanvasDropTextFormat: String, Sendable, Equatable, Hashable {
    case auto
    case markdown
    case opml
}

/// Reads the external-drop flavours off a pasteboard (SPEC §6.2): raw
/// image bytes, file URLs, a URL plus an optional page title, or text in
/// one of the three outline formats. Pure and headless so the routing
/// rules are testable without a live drag session.
public enum CanvasDropClassifier {
    public static let markdownType = NSPasteboard.PasteboardType("net.daringfireball.markdown")
    public static let opmlType = NSPasteboard.PasteboardType("org.opml.opml")
    /// The page-title companion some apps write beside `public.url`.
    public static let urlNameType = NSPasteboard.PasteboardType("public.url-name")

    /// Schemes that become link nodes (ADR-0042). Any other scheme — a
    /// `todo:`/`x-apple:` string, say — stays an outline text drop.
    public static let linkSchemes: Set<String> = ["http", "https", "mailto", "file"]

    /// The largest text payload a drop accepts: 2 MB (ADR-0042). Hover
    /// validation never reads content, so the cap is checked once when
    /// the drop is accepted; bigger payloads are refused with a beep.
    public static let maximumTextBytes = 2 * 1_024 * 1_024

    /// Every pasteboard flavour the canvas consumes (SPEC §6.2).
    public static let dropTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        .png,
        .tiff,
        .string,
        .URL,
        markdownType,
        opmlType,
    ]

    /// The flavours an outline row consumes: the same set without raw
    /// image bytes (an image is not outline content).
    public static let outlineDropTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        .string,
        .URL,
        markdownType,
        opmlType,
    ]

    /// Cheap hover validation: only the declared types are inspected,
    /// never the payload (ADR-0042). A Finder drag must not be read on
    /// every `draggingUpdated`.
    public static func declares(
        _ types: [NSPasteboard.PasteboardType], on pasteboard: NSPasteboard
    ) -> Bool {
        guard let declared = pasteboard.types else { return false }
        return declared.contains { types.contains($0) }
    }

    /// Whether a materialised outline text payload exceeds the 2 MB cap.
    public static func exceedsTextLimit(_ text: String) -> Bool {
        text.utf8.count > maximumTextBytes
    }

    /// Whether a text-file drop exceeds the 2 MB cap, from file sizes —
    /// checked before any content is read.
    public static func exceedsTextLimit(fileURLs: [URL]) -> Bool {
        var total = 0
        for url in fileURLs {
            total += (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if total > maximumTextBytes { return true }
        }
        return false
    }

    /// Raw image bytes on the first item (`.png` wins over `.tiff`).
    public static func imageData(from pasteboard: NSPasteboard) -> (data: Data, ext: String)? {
        guard let item = pasteboard.pasteboardItems?.first else { return nil }
        if let data = item.data(forType: .png) { return (data, "png") }
        if let data = item.data(forType: .tiff) { return (data, "tiff") }
        return nil
    }

    /// Every file URL on the pasteboard, in item order.
    public static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var urls: [URL] = []
        for item in pasteboard.pasteboardItems ?? [] {
            if let data = item.data(forType: .fileURL),
                let url = URL(dataRepresentation: data, relativeTo: nil)
            {
                urls.append(url)
            }
        }
        return urls
    }

    /// A dropped URL and its page title, when provided. `public.url`
    /// wins; a plain string that is one bare URL is the same intent.
    /// Only `http`, `https`, `mailto` and `file` schemes become links
    /// (ADR-0042) — anything else falls through to the text drop. The
    /// title comes from `public.url-name`, else the `.string` flavour
    /// when it is neither the URL nor another URL.
    public static func url(from pasteboard: NSPasteboard) -> (url: String, title: String?)? {
        guard let item = pasteboard.pasteboardItems?.first else { return nil }
        return url(
            declared: item.string(forType: .URL),
            string: item.string(forType: .string),
            pageTitle: item.string(forType: urlNameType))
    }

    private static func url(
        declared: String?, string: String?, pageTitle named: String?
    ) -> (url: String, title: String?)? {
        let url = declared.flatMap(linkURL) ?? string.flatMap { bareURL($0) }
        guard let url, !url.isEmpty else { return nil }
        let named = named?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title: String?
        if let named, !named.isEmpty {
            title = named
        } else if let string, string != url, bareURL(string) == nil {
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            title = trimmed.isEmpty ? nil : trimmed
        } else {
            title = nil
        }
        return (url, title)
    }

    /// The outline text on the pasteboard, with the format its declared
    /// flavour names (OPML over Markdown over auto-detected text).
    /// Suppressed when the drag is a URL: a URL drag also carries text.
    /// The `.string` flavour is read exactly once here (ADR-0042).
    public static func text(from pasteboard: NSPasteboard) -> (text: String, format: CanvasDropTextFormat)? {
        guard let item = pasteboard.pasteboardItems?.first else { return nil }
        let plain = item.string(forType: .string)
        guard url(declared: item.string(forType: .URL), string: plain, pageTitle: nil) == nil else {
            return nil
        }
        if let opml = item.string(forType: opmlType), !opml.isEmpty {
            return (opml, .opml)
        }
        if let markdown = item.string(forType: markdownType), !markdown.isEmpty {
            return (markdown, .markdown)
        }
        if let plain, !plain.isEmpty {
            return (plain, .auto)
        }
        return nil
    }

    /// Text from a file-URL drop: every file must be a text outline
    /// (`.opml`, `.md`/`.markdown`, `.txt`/`.text`), read as UTF-8 and
    /// joined with newlines. Mixed formats fall back to auto-detection.
    /// `nil` when the drop contains anything else (an image, a PDF, …).
    public static func text(fromFileURLs urls: [URL]) -> (text: String, format: CanvasDropTextFormat)? {
        guard !urls.isEmpty else { return nil }
        var parts: [String] = []
        var formats = Set<CanvasDropTextFormat>()
        for url in urls {
            guard let format = textFormat(for: url),
                let text = try? String(contentsOf: url, encoding: .utf8)
            else { return nil }
            parts.append(text)
            formats.insert(format)
        }
        let resolved: CanvasDropTextFormat = formats.count == 1 ? formats.first ?? .auto : .auto
        return (parts.joined(separator: "\n"), resolved)
    }

    /// The outline format a file extension names, or nil for a
    /// non-text file.
    public static func textFormat(for url: URL) -> CanvasDropTextFormat? {
        switch url.pathExtension.lowercased() {
        case "opml": return .opml
        case "md", "markdown": return .markdown
        case "txt", "text": return .auto
        default: return nil
        }
    }

    private static func bareURL(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
            !trimmed.contains(where: \.isWhitespace),
            isLinkURL(trimmed)
        else { return nil }
        return trimmed
    }

    /// An allowed link scheme. A malformed URL is not a link.
    static func isLinkURL(_ text: String) -> Bool {
        guard let scheme = URLComponents(string: text)?.scheme?.lowercased() else { return false }
        return linkSchemes.contains(scheme)
    }

    /// A declared `public.url` that names one of the allowed schemes.
    static func linkURL(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, isLinkURL(trimmed) else { return nil }
        return trimmed
    }
}

/// Marks a view whose drags are edits inside the canvas itself (the
/// inline title editor, the connection-label editor), never external
/// content. Dragging selected title text out of the editor and onto the
/// canvas must not create a second node (ADR-0042).
protocol CanvasInternalDragSource: AnyObject {}

/// Finder/app drops on the canvas (SPEC §6.2 "Drop from Finder or
/// other apps"): images become node images (F-CNT-2), text, Markdown
/// and OPML become a hierarchy, URLs become link nodes (F-OUT-4 does
/// the same for the outline), and anything else becomes an attachment
/// (F-CNT-7) — on a node when the drop landed on one, else as a new
/// root at the drop point. The view only routes: the host's closures
/// own every model change (SPEC §11.3), each one undo step.
extension CanvasView {
    /// Every pasteboard flavour the canvas accepts (SPEC §6.2).
    public static let dropTypes: [NSPasteboard.PasteboardType] = CanvasDropClassifier.dropTypes

    /// Called by the host (App-side wiring); registers every external
    /// drop flavour — files, images, text, Markdown, OPML and URLs.
    public func registerFileDrop() {
        registerForDraggedTypes(Self.dropTypes)
    }

    /// A finished text drop: the text plus the format its pasteboard
    /// flavour declared, the node under the cursor (nil on empty
    /// canvas) and the drop point in model space (the host turns it
    /// into a floating root's offset).
    public var onDropText:
        ((_ text: String, _ format: CanvasDropTextFormat, _ nodeID: String?, _ modelPoint: CGPoint) -> Void)?
    {
        get { decorationActions.onDropText }
        set { decorationActions.onDropText = newValue }
    }

    /// A finished URL drop: the URL, its page title when the pasteboard
    /// supplied one, the node under the cursor and the model-space
    /// drop point.
    public var onDropURL: ((_ url: String, _ title: String?, _ nodeID: String?, _ modelPoint: CGPoint) -> Void)?
    {
        get { decorationActions.onDropURL }
        set { decorationActions.onDropURL = newValue }
    }

    /// The node a drop lands on at `viewPoint` (nil on empty canvas).
    /// The same hit-test the drag-reparent path uses.
    public func dropTargetID(at viewPoint: CGPoint) -> String? {
        nodeID(at: viewPoint)
    }

    /// True when a drag started inside one of the canvas's own inline
    /// editors (ADR-0042): selected title text dragged out of the node
    /// editor is an edit, not a new node.
    static func isInternalDragSource(_ source: Any?) -> Bool {
        source is CanvasInternalDragSource
    }

    private func isInternalDrag(_ sender: NSDraggingInfo) -> Bool {
        Self.isInternalDragSource(sender.draggingSource)
    }

    /// Hover validation reads the declared types only; the payload is
    /// materialised once, on accept (ADR-0042).
    private func usableDrop(_ pasteboard: NSPasteboard) -> Bool {
        CanvasDropClassifier.declares(Self.dropTypes, on: pasteboard)
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isEditing, !isInternalDrag(sender), usableDrop(sender.draggingPasteboard) else {
            return []
        }
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isEditing, !isInternalDrag(sender), usableDrop(sender.draggingPasteboard) else {
            return []
        }
        let point = convert(sender.draggingLocation, from: nil)
        overlays.showDropHighlight(self, id: dropTargetID(at: point))
        return .copy
    }

    public override func draggingExited(_ sender: NSDraggingInfo?) {
        overlays.clearDropHighlight()
    }

    public override func draggingEnded(_ sender: NSDraggingInfo) {
        overlays.clearDropHighlight()
    }

    public override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard !isEditing, !isInternalDrag(sender) else { return false }
        let point = convert(sender.draggingLocation, from: nil)
        let target = dropTargetID(at: point)
        let modelPoint = camera.modelPoint(for: point)
        let handled = performDrop(
            sender.draggingPasteboard, targetID: target, modelPoint: modelPoint)
        overlays.clearDropHighlight()
        return handled
    }

    /// Routes one pasteboard into the host closures. Internal so the
    /// routing tests can drive it without a real drag session.
    @discardableResult
    func performDrop(
        _ pasteboard: NSPasteboard, targetID: String?, modelPoint: CGPoint
    ) -> Bool {
        if let image = CanvasDropClassifier.imageData(from: pasteboard),
            let url = Self.writeTemporary(image.data, ext: image.ext)
        {
            onDropFiles?([url], targetID, modelPoint)
            return true
        }
        let files = CanvasDropClassifier.fileURLs(from: pasteboard)
        if !files.isEmpty {
            let textFiles = files.allSatisfy { CanvasDropClassifier.textFormat(for: $0) != nil }
            if textFiles, CanvasDropClassifier.exceedsTextLimit(fileURLs: files) {
                NSSound.beep()
                return true
            }
            if let text = CanvasDropClassifier.text(fromFileURLs: files) {
                onDropText?(text.text, text.format, targetID, modelPoint)
            } else {
                onDropFiles?(files, targetID, modelPoint)
            }
            return true
        }
        if let url = CanvasDropClassifier.url(from: pasteboard) {
            onDropURL?(url.url, url.title, targetID, modelPoint)
            return true
        }
        if let text = CanvasDropClassifier.text(from: pasteboard) {
            guard !CanvasDropClassifier.exceedsTextLimit(text.text) else {
                NSSound.beep()
                return true
            }
            onDropText?(text.text, text.format, targetID, modelPoint)
            return true
        }
        return false
    }

    /// Raw image bytes from a drag land in a temp file so the host's
    /// file-based import path (downscale + content-addressed store)
    /// treats them uniformly.
    private static func writeTemporary(_ data: Data, ext: String) -> URL? {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("arbor-drop-\(UUID().uuidString).\(ext)")
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            return nil
        }
        return url
    }
}
