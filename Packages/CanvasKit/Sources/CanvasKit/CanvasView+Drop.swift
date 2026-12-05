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
    /// The title comes from `public.url-name`, else the `.string`
    /// flavour when it is neither the URL nor another URL.
    public static func url(from pasteboard: NSPasteboard) -> (url: String, title: String?)? {
        guard let item = pasteboard.pasteboardItems?.first else { return nil }
        let declared = item.string(forType: .URL)
        let string = item.string(forType: .string)
        let url = declared ?? string.flatMap { bareURL($0) }
        guard let url, !url.isEmpty else { return nil }
        let named = item.string(forType: urlNameType)?.trimmingCharacters(in: .whitespacesAndNewlines)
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
    public static func text(from pasteboard: NSPasteboard) -> (text: String, format: CanvasDropTextFormat)? {
        guard url(from: pasteboard) == nil,
            let item = pasteboard.pasteboardItems?.first
        else { return nil }
        if let opml = item.string(forType: opmlType), !opml.isEmpty {
            return (opml, .opml)
        }
        if let markdown = item.string(forType: markdownType), !markdown.isEmpty {
            return (markdown, .markdown)
        }
        if let plain = item.string(forType: .string), !plain.isEmpty {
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
            let components = URLComponents(string: trimmed),
            components.scheme != nil
        else { return nil }
        return trimmed
    }
}

/// Finder/app drops on the canvas (SPEC §6.2 "Drop from Finder or
/// other apps"): images become node images (F-CNT-2), text, Markdown
/// and OPML become a hierarchy, URLs become link nodes (F-OUT-4 does
/// the same for the outline), and anything else becomes an attachment
/// (F-CNT-7) — on a node when the drop landed on one, else as a new
/// root at the drop point. The view only routes: the host's closures
/// own every model change (SPEC §11.3), each one undo step.
extension CanvasView {
    /// Every pasteboard flavour the canvas accepts (SPEC §6.2).
    public static let dropTypes: [NSPasteboard.PasteboardType] = [
        .fileURL,
        .png,
        .tiff,
        .string,
        .URL,
        CanvasDropClassifier.markdownType,
        CanvasDropClassifier.opmlType,
    ]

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

    private func usableDrop(_ pasteboard: NSPasteboard) -> Bool {
        if CanvasDropClassifier.imageData(from: pasteboard) != nil { return true }
        if !CanvasDropClassifier.fileURLs(from: pasteboard).isEmpty { return true }
        if CanvasDropClassifier.url(from: pasteboard) != nil { return true }
        return CanvasDropClassifier.text(from: pasteboard) != nil
    }

    public override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isEditing, usableDrop(sender.draggingPasteboard) else { return [] }
        return .copy
    }

    public override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !isEditing, usableDrop(sender.draggingPasteboard) else { return [] }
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
        guard !isEditing else { return false }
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
            onDropFiles?([url], targetID)
            return true
        }
        let files = CanvasDropClassifier.fileURLs(from: pasteboard)
        if !files.isEmpty {
            if let text = CanvasDropClassifier.text(fromFileURLs: files) {
                onDropText?(text.text, text.format, targetID, modelPoint)
            } else {
                onDropFiles?(files, targetID)
            }
            return true
        }
        if let url = CanvasDropClassifier.url(from: pasteboard) {
            onDropURL?(url.url, url.title, targetID, modelPoint)
            return true
        }
        if let text = CanvasDropClassifier.text(from: pasteboard) {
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
