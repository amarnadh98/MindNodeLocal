import AppKit
import MapCore
import MapIO
import MapRender
import Observation

/// One or more drawings kept for reuse, with the files of their pictures.
struct SavedShape: Codable, Identifiable {
    var id = UUID()
    var name: String
    var elements: [DrawElement]
    var assets: [String: Data] = [:]
}

/// "My Shapes" (F-DRW-15): one JSON file per shape under Application
/// Support/Arbor/Shapes, shared by every document.
@MainActor
@Observable
final class ShapeLibrary {
    static let shared = ShapeLibrary()

    /// In the order they are shown: by name.
    private(set) var shapes: [SavedShape] = []
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private var thumbnails: [String: CGImage] = [:]

    /// `directory` is injectable so tests stay out of the real library.
    init(directory: URL? = nil) {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.directory = directory ?? support.appending(path: "Arbor/Shapes", directoryHint: .isDirectory)
        let files = try? FileManager.default.contentsOfDirectory(at: self.directory, includingPropertiesForKeys: nil)
        shapes = (files ?? []).filter { $0.pathExtension == "json" }.compactMap {
            (try? Data(contentsOf: $0)).flatMap { try? JSONDecoder().decode(SavedShape.self, from: $0) }
        }
        sort()
    }

    func add(_ new: [SavedShape]) throws {
        for shape in new {
            try write(shape)
            shapes.append(shape)
        }
        sort()
    }

    func rename(_ id: UUID, to name: String) throws {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = shapes.firstIndex(where: { $0.id == id }) else { return }
        var shape = shapes[index]
        shape.name = name
        try write(shape)
        shapes[index] = shape
        sort()
    }

    /// Moves the shape's file to the Trash; what was drawn with it stays.
    func remove(_ id: UUID) throws {
        try FileManager.default.trashItem(at: url(of: id), resultingItemURL: nil)
        shapes.removeAll { $0.id == id }
    }

    /// Adds the shapes of an Excalidraw library file, except the ones
    /// already here from an earlier import; returns how many.
    func importLibrary(_ data: Data) throws -> Int {
        let new = try ExcalidrawIO.importLibrary(data).map { item in
            SavedShape(name: item.name ?? Self.name(for: item.elements), elements: SketchText.settled(item.elements))
        }
        var known = Set(shapes.map { Self.look(of: $0.elements) })
        let unknown = new.filter { known.insert(Self.look(of: $0.elements)).inserted }
        try add(unknown)
        return unknown.count
    }

    /// The elements without what differs between two copies of a drawing.
    private static func look(of elements: [DrawElement]) -> [DrawElement] {
        let order = Dictionary(
            elements.enumerated().map { ($1.id, "\($0)") }, uniquingKeysWith: { first, _ in first })
        return elements.map { element in
            var element = element
            element.id = order[element.id] ?? ""
            element.group = element.group == nil ? nil : "group"
            element.seed = 0
            if let target = element.start?.target { element.start?.target = order[target] ?? "" }
            if let target = element.end?.target { element.end?.target = order[target] ?? "" }
            return element
        }
    }

    /// The first words in it, else what it is.
    static func name(for elements: [DrawElement]) -> String {
        let words = elements.lazy.compactMap(\.text).first { !$0.isEmpty }
        if let words { return String(words.split(separator: "\n").joined(separator: " ").prefix(40)) }
        return elements.count == 1 ? elements[0].kind.rawValue.capitalized : "Drawing"
    }

    /// A 2× picture that fits `size`.
    func thumbnail(of shape: SavedShape, size: CGSize, variant: ThemeVariant) -> CGImage? {
        let key = "\(shape.id)-\(variant)"
        if let known = thumbnails[key] { return known }
        let placed = DrawingPlacement.place(
            shape.elements,
            pictures: { shape.assets[$0].flatMap { MediaAssetStore.decode($0, longEdge: 256) } },
            nodeFrames: { _ in nil })
        let bounds = placed.reduce(CGRect.null) { $0.union($1.paintBounds) }
        guard !bounds.isNull, bounds.width > 0, bounds.height > 0,
            let context = CGContext(
                data: nil, width: Int(size.width * 2), height: Int(size.height * 2), bitsPerComponent: 8,
                bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }
        let scale = min(size.width / bounds.width, size.height / bounds.height, 1)
        context.translateBy(x: size.width, y: size.height)
        context.scaleBy(x: 2 * scale, y: -2 * scale)
        context.translateBy(x: -bounds.midX, y: -bounds.midY)
        for drawing in placed { SketchRenderer.draw(drawing, variant: variant, in: context) }
        thumbnails[key] = context.makeImage()
        return thumbnails[key]
    }

    private func url(of id: UUID) -> URL { directory.appending(path: "\(id.uuidString).json") }

    private func write(_ shape: SavedShape) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(shape).write(to: url(of: shape.id), options: .atomic)
    }

    private func sort() {
        shapes.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}
