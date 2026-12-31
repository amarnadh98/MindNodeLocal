import Foundation
import MapCore

/// Reads and writes `.excalidraw` files (ADR-0049): plain JSON with an
/// `elements` array. Labels, arrow attachments, groups, colors and the
/// hand-drawn look survive both ways. Shapes Excalidraw lacks (database,
/// cloud, …) are written as its nearest shape and tagged, so a round trip
/// through Arbor restores them.
public enum ExcalidrawIO {
    private static let format = "excalidraw"
    private static let kindTag = "arborKind"

    // MARK: import

    public static func importDocument(_ data: Data) throws -> MapModel {
        let elements = try importElements(data)
        guard !elements.isEmpty else { throw DocumentIOError.emptyDocument(format: format) }
        var model = MapModel.emptyDocument()
        model.nodes = [:]
        model.roots = []
        model.drawings = elements
        return model
    }

    /// Elements from text copied out of Excalidraw, or nil if it is not that.
    public static func pastedElements(_ text: String) -> [DrawElement]? {
        guard text.hasPrefix("{"), text.contains("excalidraw"),
            let elements = try? importElements(Data(text.utf8)), !elements.isEmpty
        else { return nil }
        return elements
    }

    /// The pictures a file or clipboard text carries, by the asset name its
    /// imported elements use.
    public static func pictures(in data: Data) -> [String: Data] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return Dictionary(files(root).values.map { ($0.name, $0.data) }, uniquingKeysWith: { first, _ in first })
    }

    /// Embedded images by Excalidraw's file id.
    private static func files(_ root: [String: Any]) -> [String: (name: String, data: Data)] {
        let types = [
            "image/png": "png", "image/jpeg": "jpg", "image/jpg": "jpg", "image/gif": "gif", "image/webp": "webp",
            "image/svg+xml": "svg",
        ]
        return (root["files"] as? [String: Any] ?? [:]).compactMapValues { value in
            guard let url = (value as? [String: Any])?["dataURL"] as? String, url.hasPrefix("data:"),
                let comma = url.firstIndex(of: ","), url[..<comma].hasSuffix(";base64"),
                let ext = types[String(url[url.index(url.startIndex, offsetBy: 5)..<comma].dropLast(7))],
                let data = Data(base64Encoded: String(url[url.index(after: comma)...]))
            else { return nil }
            return (ArborPackage.assetFilename(data, ext: ext), data)
        }
    }

    public static func importElements(_ data: Data) throws -> [DrawElement] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let raw = root["elements"] as? [[String: Any]]
        else { throw DocumentIOError.malformed(format: format, reason: "no list of elements") }
        return elements(raw, files: files(root))
    }

    private static func elements(
        _ raw: [[String: Any]], files: [String: (name: String, data: Data)]
    ) -> [DrawElement] {
        let live = raw.filter { $0["isDeleted"] as? Bool != true }
        var result: [DrawElement] = []
        var labels: [String: [String: Any]] = [:]
        let containers = Set(
            live.filter { ["rectangle", "ellipse", "diamond", "arrow", "line"].contains($0["type"] as? String ?? "") }
                .compactMap { $0["id"] as? String })
        for item in live where item["type"] as? String == "text" {
            if let holder = item["containerId"] as? String, containers.contains(holder) {
                labels[holder] = item
            }
        }
        for item in live {
            if let holder = item["containerId"] as? String, containers.contains(holder) { continue }
            if var element = element(item, label: (item["id"] as? String).flatMap { labels[$0] }) {
                if let file = (item["fileId"] as? String).flatMap({ files[$0] }) {
                    element.kind = .image
                    element.asset = file.name
                    element.text = nil
                }
                result.append(element)
            }
        }
        // An arrow may point at something that was not imported.
        let shapes = Set(result.filter(\.kind.holdsText).map(\.id))
        for index in result.indices {
            if let id = result[index].start?.target, !shapes.contains(id) { result[index].start = nil }
            if let id = result[index].end?.target, !shapes.contains(id) { result[index].end = nil }
        }
        return result
    }

    private static func element(_ item: [String: Any], label: [String: Any]?) -> DrawElement? {
        func number(_ key: String) -> Double? {
            guard let value = (item[key] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
            return value
        }
        guard let type = item["type"] as? String, let x = number("x"), let y = number("y") else { return nil }
        guard let kind = kind(of: item, type: type) else { return nil }
        var style = style(of: item, label: label, kind: kind, type: type)
        if ["rectangle", "ellipse", "diamond", "line"].contains(type), item["strokeColor"] as? String == "transparent" {
            // No outline there; with no fill or words either, nothing at all.
            guard style.fill != nil || label != nil else { return nil }
            style.stroke = DrawStyle.noStroke
        }
        var text = (label ?? item)["originalText"] as? String ?? (label ?? item)["text"] as? String
        if type == "image" { text = "Image" }
        if type.hasSuffix("frame") {
            text = item["name"] as? String
        }
        var result = DrawElement(
            id: item["id"] as? String ?? UUID().uuidString, kind: kind, x: x, y: y,
            width: abs(number("width") ?? 0), height: abs(number("height") ?? 0),
            text: kind.takesLabel && text?.isEmpty == false ? text : nil, style: style,
            seed: Int(min(max(number("seed") ?? 1, 1), 1e9)),
            group: (item["groupIds"] as? [String])?.last, locked: item["locked"] as? Bool == true ? true : nil)
        if kind.takesAngle, let angle = number("angle"), abs(angle) > 1e-6 {
            result.angle = angle.remainder(dividingBy: 2 * .pi)
        }
        if kind.isLinear || kind == .pen {
            let pairs = (item["points"] as? [[NSNumber]] ?? []).filter { $0.count >= 2 }
            guard !pairs.isEmpty else { return nil }
            result.setPoints(
                rotated(
                    pairs.map { ModelOffset(x: x + $0[0].doubleValue, y: y + $0[1].doubleValue) },
                    by: number("angle") ?? 0))
            result.start = binding(item["startBinding"])
            result.end = binding(item["endBinding"])
        }
        return result
    }

    private static func number(_ item: [String: Any], _ key: String) -> Double? {
        guard let value = (item[key] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
        return value
    }

    private static func kind(of item: [String: Any], type: String) -> DrawElement.Kind? {
        switch type {
        case "rectangle", "ellipse", "diamond":
            let tagged = (item["customData"] as? [String: Any])?[kindTag] as? String
            return tagged.flatMap(DrawElement.Kind.init) ?? DrawElement.Kind(rawValue: type)
        case "frame", "magicframe": return .frame
        case "image", "embeddable", "iframe": return .rectangle
        case "arrow": return .arrow
        case "line": return .line
        case "freedraw": return .pen
        case "text": return .text
        default: return nil
        }
    }

    private static func style(
        of item: [String: Any], label: [String: Any]?, kind: DrawElement.Kind, type: String
    ) -> DrawStyle {
        var style = DrawStyle()
        style.stroke = colorName(item["strokeColor"] as? String, fill: false) ?? "ink"
        style.fill = colorName(item["backgroundColor"] as? String, fill: true)
        switch item["fillStyle"] as? String {
        case "solid": style.fillStyle = .solid
        case "cross-hatch": style.fillStyle = .crossHatch
        default: style.fillStyle = .hachure
        }
        style.strokeWidth = min(max(number(item, "strokeWidth") ?? 2, 0.5), 40)
        style.dash = (item["strokeStyle"] as? String).flatMap(DrawStyle.Dash.init) ?? .solid
        let roughness = number(item, "roughness") ?? 1
        style.sloppiness = roughness < 0.5 ? .clean : roughness < 1.5 ? .sketchy : .wild
        // Files from before 2022, as many shape libraries are, say it in words.
        style.rounded = item["roundness"] is [String: Any] || item["strokeSharpness"] as? String == "round"
        style.opacity = min(max((number(item, "opacity") ?? 100) / 100, 0.05), 1)
        if kind == .arrow {
            style.startHead = head(item["startArrowhead"])
            style.endHead = head(item["endArrowhead"])
        }
        if item["elbowed"] as? Bool == true {
            style.route = .elbow
        } else if kind.isLinear, style.rounded {
            style.route = .curved
        }
        if type.hasSuffix("frame") {
            style.dash = .dashed
            style.sloppiness = .clean
            style.align = .left
        }
        if let words = label ?? (kind == .text ? item : nil) { applyFont(words, to: &style) }
        return style
    }

    private static func applyFont(_ words: [String: Any], to style: inout DrawStyle) {
        style.fontSize = min(max((words["fontSize"] as? NSNumber)?.doubleValue ?? 20, 6), 400)
        style.align = (words["textAlign"] as? String).flatMap(DrawStyle.Align.init) ?? .center
        switch (words["fontFamily"] as? NSNumber)?.intValue {
        case 2, 6, 9: style.font = .sans
        case 3, 8: style.font = .mono
        default: style.font = .hand
        }
    }

    private static func binding(_ value: Any?) -> DrawBinding? {
        guard let value = value as? [String: Any], let target = value["elementId"] as? String else { return nil }
        let fixed = value["fixedPoint"] as? [NSNumber] ?? []
        guard fixed.count == 2 else { return DrawBinding(target: target) }
        return DrawBinding(
            target: target, fx: min(max(fixed[0].doubleValue, 0), 1),
            fy: min(max(fixed[1].doubleValue, 0), 1))
    }

    private static func head(_ value: Any?) -> DrawStyle.Head {
        switch value as? String {
        case nil: .none
        case "triangle", "triangle_outline", "diamond", "diamond_outline": .triangle
        case "dot", "circle", "circle_outline": .dot
        case "bar": .bar
        default: .arrow
        }
    }

    // MARK: export

    /// `pictures`: an asset's PNG bytes; one without them becomes a box.
    public static func exportDocument(
        _ elements: [DrawElement], pictures: (String) -> Data? = { _ in nil }
    ) throws -> Data {
        var items: [[String: Any]] = []
        var files: [String: Any] = [:]
        for element in elements {
            var item = base(element)
            // Both sides of an attachment name each other.
            var bound: [[String: Any]] = elements.filter {
                $0.start?.target == element.id || $0.end?.target == element.id
            }.map { ["id": $0.id, "type": "arrow"] }
            var label: [String: Any]?
            switch element.kind {
            case .line, .arrow, .pen:
                item["points"] = (element.points ?? []).map { [$0.x - element.x, $0.y - element.y] }
                item["lastCommittedPoint"] = NSNull()
                if element.kind == .pen {
                    item["type"] = "freedraw"
                    item["pressures"] = [Double]()
                    item["simulatePressure"] = true
                } else {
                    item["type"] = element.kind.rawValue
                    item["startBinding"] = exported(element.start, in: elements)
                    item["endBinding"] = exported(element.end, in: elements)
                    let isArrow = element.kind == .arrow
                    item["startArrowhead"] = isArrow ? exported(element.style.startHead) : NSNull()
                    item["endArrowhead"] = isArrow ? exported(element.style.endHead) : NSNull()
                    item["roundness"] = element.style.route == .curved ? ["type": 2] : NSNull()
                    if isArrow { item["elbowed"] = element.style.route == .elbow }
                    label = self.label(of: element)
                }
            case .text:
                item["type"] = "text"
                item.merge(words(element, container: nil)) { $1 }
            default:
                let native: [DrawElement.Kind: String] = [
                    .rectangle: "rectangle", .ellipse: "ellipse", .diamond: "diamond", .cloud: "ellipse",
                ]
                item["type"] = native[element.kind] ?? "rectangle"
                if element.kind == .note { item["fillStyle"] = "solid" }
                if item["type"] as? String != element.kind.rawValue {
                    item["customData"] = [kindTag: element.kind.rawValue]
                }
                label = self.label(of: element)
                if let asset = element.asset, let data = pictures(asset) {
                    item["type"] = "image"
                    item["fileId"] = asset
                    item["status"] = "saved"
                    item["scale"] = [1, 1]
                    item["customData"] = nil
                    files[asset] =
                        [
                            "id": asset, "mimeType": mimeType(asset), "created": 1,
                            "dataURL": "data:\(mimeType(asset));base64," + data.base64EncodedString(),
                        ] as [String: Any]
                    // An image holds no words there: the caption is free text.
                    label?["containerId"] = NSNull()
                }
            }
            if item["type"] as? String != "image", let id = label?["id"] as? String {
                bound.append(["id": id, "type": "text"])
            }
            item["boundElements"] = bound.isEmpty ? NSNull() : bound
            items.append(item)
            if let label { items.append(label) }
        }
        return try JSONSerialization.data(
            withJSONObject: [
                "type": "excalidraw", "version": 2, "source": "arbor", "elements": items,
                "appState": ["viewBackgroundColor": "#ffffff", "gridSize": NSNull()],
                "files": files,
            ] as [String: Any], options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    }

    /// The words on a shape or a line, as the text element Excalidraw
    /// binds to its container.
    private static func label(of element: DrawElement) -> [String: Any]? {
        guard let words = element.text, !words.isEmpty else { return nil }
        var text = base(element)
        text["id"] = element.id + "-label"
        text["type"] = "text"
        text["backgroundColor"] = "transparent"
        text["roundness"] = NSNull()
        text["boundElements"] = NSNull()
        text.merge(self.words(element, container: element.id)) { $1 }
        let lines = words.split(separator: "\n")
        let height = Double(lines.count) * element.style.fontSize * 1.25
        text["x"] = element.x + 5
        text["width"] = max(element.width - 10, 1)
        text["y"] = element.kind == .frame ? element.y + 5 : element.y + (element.height - height) / 2
        text["height"] = height
        if element.kind == .image { text["y"] = element.y + element.height + 4 }
        if element.kind.isLinear, let points = element.points, !points.isEmpty {
            // The middle point, or between the middle two.
            let (one, two) = (points[(points.count - 1) / 2], points[points.count / 2])
            let width = Double(lines.map(\.count).max() ?? 1) * element.style.fontSize * 0.55
            text["x"] = (one.x + two.x) / 2 - width / 2
            text["y"] = (one.y + two.y) / 2 - height / 2
            text["width"] = width
        }
        return text
    }

    private static func base(_ element: DrawElement) -> [String: Any] {
        let style = element.style
        let fillStyles: [DrawStyle.FillStyle: String] = [
            .hachure: "hachure", .crossHatch: "cross-hatch", .solid: "solid",
        ]
        let roughness: [DrawStyle.Sloppiness: Int] = [.clean: 0, .sketchy: 1, .wild: 2]
        return [
            "id": element.id, "x": element.x, "y": element.y, "width": element.width,
            "height": element.height, "angle": element.angle ?? 0,
            "strokeColor": hex(style.stroke, fill: false),
            "backgroundColor": style.fill.map { hex($0, fill: true) } ?? "transparent",
            "fillStyle": fillStyles[style.fillStyle] ?? "hachure", "strokeWidth": style.strokeWidth,
            "strokeStyle": style.dash.rawValue, "roughness": roughness[style.sloppiness] ?? 1,
            "opacity": Int((style.opacity * 100).rounded()),
            "groupIds": element.group.map { [$0] } ?? [String](), "frameId": NSNull(),
            "roundness": style.rounded && element.kind.isShape ? ["type": 3] : NSNull(),
            "seed": element.seed, "version": 1, "versionNonce": element.seed, "isDeleted": false,
            "updated": 1, "link": NSNull(), "locked": element.isLocked,
        ]
    }

    private static func words(_ element: DrawElement, container: String?) -> [String: Any] {
        let families: [DrawStyle.Font: Int] = [.hand: 5, .sans: 2, .serif: 2, .mono: 3]
        return [
            "text": element.text ?? "", "originalText": element.text ?? "",
            "fontSize": element.style.fontSize, "fontFamily": families[element.style.font] ?? 5,
            "textAlign": element.style.align.rawValue,
            "verticalAlign": container == nil || element.kind == .frame ? "top" : "middle",
            "containerId": container ?? NSNull(), "lineHeight": 1.25, "autoResize": true,
        ]
    }

    private static func exported(_ binding: DrawBinding?, in elements: [DrawElement]) -> Any {
        guard let binding, elements.contains(where: { $0.id == binding.target }) else { return NSNull() }
        return [
            "elementId": binding.target, "focus": 0, "gap": 6, "fixedPoint": [binding.fx, binding.fy],
        ] as [String: Any]
    }

    private static func exported(_ head: DrawStyle.Head) -> Any {
        head == .none ? NSNull() : head.rawValue
    }

    // MARK: colors

    /// Common Excalidraw swatches map onto palette names, so imported
    /// drawings adapt to dark mode; anything else stays a literal color.
    private static let strokes = [
        "ink": "#1e1e1e", "gray": "#868e96", "red": "#e03131", "orange": "#e8590c", "yellow": "#f08c00",
        "green": "#2f9e44", "teal": "#099268", "blue": "#1971c2", "purple": "#6741d9", "pink": "#c2255c",
    ]
    private static let fills = [
        "ink": "#e9ecef", "gray": "#f1f3f5", "red": "#ffc9c9", "orange": "#ffd8a8", "yellow": "#ffec99",
        "green": "#b2f2bb", "teal": "#96f2d7", "blue": "#a5d8ff", "purple": "#d0bfff", "pink": "#fcc2d7",
    ]

    private static func hex(_ name: String, fill: Bool) -> String {
        if name == DrawStyle.noStroke { return "transparent" }
        return name.hasPrefix("#") ? name : (fill ? fills : strokes)[name] ?? "#1e1e1e"
    }

    private static func colorName(_ value: String?, fill: Bool) -> String? {
        guard var value = value?.lowercased() else { return nil }
        value = cssNames[value] ?? value
        guard value.hasPrefix("#") else { return nil }
        if value == "#000000" || value == "#000" { return "ink" }
        if value.count == 4 { value = "#" + value.dropFirst().map { "\($0)\($0)" }.joined() }
        guard value.count >= 7 else { return nil }
        value = String(value.prefix(7))
        return (fill ? fills : strokes).first { $0.value == value }?.key ?? value.uppercased()
    }
}

extension ExcalidrawIO {
    /// The color words found in older files.
    private static let cssNames = [
        "black": "#000000", "white": "#ffffff", "red": "#e03131", "orange": "#e8590c", "yellow": "#ffec99",
        "green": "#2f9e44", "blue": "#1971c2", "purple": "#6741d9", "pink": "#c2255c", "gray": "#868e96",
        "grey": "#868e96",
    ]

    /// The shapes of an `.excalidrawlib` file: named items in version 2,
    /// bare lists of elements in version 1.
    public static func importLibrary(_ data: Data) throws -> [(name: String?, elements: [DrawElement])] {
        let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let items =
            (root?["libraryItems"] as? [[String: Any]])?.map {
                ($0["name"] as? String, $0["elements"] as? [[String: Any]] ?? [])
            } ?? (root?["library"] as? [[[String: Any]]])?.map { (nil, $0) }
        guard let items else { throw DocumentIOError.malformed(format: format, reason: "not a shape library") }
        let shapes = items.map { item in
            (name: item.0?.isEmpty == false ? item.0 : nil, elements: elements(item.1, files: [:]))
        }.filter { !$0.elements.isEmpty }
        guard !shapes.isEmpty else { throw DocumentIOError.emptyDocument(format: format) }
        return shapes
    }

    private static func mimeType(_ asset: String) -> String {
        switch (asset as NSString).pathExtension {
        case "svg": "image/svg+xml"
        case "jpg", "jpeg": "image/jpeg"
        case "gif": "image/gif"
        case "webp": "image/webp"
        default: "image/png"
        }
    }

    private static func rotated(_ points: [ModelOffset], by angle: Double) -> [ModelOffset] {
        guard abs(angle) > 0.0001 else { return points }
        let xs = points.map(\.x)
        let ys = points.map(\.y)
        let midX = ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2
        let midY = ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2
        return points.map {
            ModelOffset(
                x: midX + ($0.x - midX) * cos(angle) - ($0.y - midY) * sin(angle),
                y: midY + ($0.x - midX) * sin(angle) + ($0.y - midY) * cos(angle))
        }
    }
}
