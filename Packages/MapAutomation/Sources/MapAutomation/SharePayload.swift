import Foundation

/// One capture from the macOS Share extension (SPEC §5.16 F-INT-6): text,
/// a web URL or an image, plus the destination the user picked in the
/// share sheet. Pure and `Codable` so the extension and the app agree on
/// exactly one wire value (the app never sees AppKit types from the
/// extension).
public struct SharePayload: Codable, Equatable, Sendable {
    /// Where the app should put the capture.
    public enum Destination: String, Codable, Equatable, Sendable, CaseIterable {
        /// A fresh untitled map (the `x-arbor://new` contract).
        case newMap
        /// The configured Inbox document (the Services contract).
        case inbox
    }

    /// What was shared.
    public enum Content: Codable, Equatable, Sendable {
        /// Selected text or a whole document, parsed by the same importer
        /// as a paste (indented text, Markdown, OPML).
        case text(String)
        /// A web URL, stored as the node's link (F-CNT-4).
        case url(String)
        /// An image, already converted to PNG by the extension. The
        /// associated value is the pixel size after downscaling, used for
        /// the node's display size (F-CNT-2).
        case image(pixelSize: [Double])
    }

    public var destination: Destination
    /// The share sheet's optional title. For a new map it names the
    /// document; for the Inbox it names the inserted item.
    public var title: String?
    public var content: Content

    public init(destination: Destination, title: String? = nil, content: Content) {
        self.destination = destination
        self.title = title
        self.content = content
    }
}
