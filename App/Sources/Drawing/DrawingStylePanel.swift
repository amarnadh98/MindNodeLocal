import CanvasKit
import MapCore
import MapRender
import SwiftUI

/// The look of the selected drawings — or of the next one while a tool
/// is in hand. Only the controls that apply are shown.
struct DrawingStylePanel: View {
    let model: DrawingModel
    @Environment(\.colorScheme) private var colorScheme

    private var style: DrawStyle { model.style }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            if let shape = model.changeableShape { shapeMenu(shape) }
            section(model.hasOnlyText ? "Color" : "Stroke") {
                swatches(selected: style.stroke, isFill: false) { name in
                    if let name { set { $0.stroke = name } }
                }
            }
            if model.hasFill {
                section("Fill") {
                    swatches(selected: style.fill, isFill: true) { name in set { $0.fill = name } }
                }
                if style.fill != nil, model.kinds != [.note] {
                    row("Fill style", DrawStyle.FillStyle.allCases, style.fillStyle) { value in
                        set { $0.fillStyle = value }
                    }
                }
            }
            if !model.hasOnlyText {
                row("Width", [1.25, 2, 4], style.strokeWidth) { value in set { $0.strokeWidth = value } }
            }
            if model.hasShapes || model.hasLines {
                row("Line", DrawStyle.Dash.allCases, style.dash) { value in set { $0.dash = value } }
                row("Hand", DrawStyle.Sloppiness.allCases, style.sloppiness) { value in
                    set { $0.sloppiness = value }
                }
            }
            if !model.kinds.isDisjoint(with: [.rectangle, .diamond, .hexagon, .parallelogram, .frame]) {
                row("Corners", [true, false], style.rounded) { value in set { $0.rounded = value } }
            }
            if model.hasLines {
                row("Route", DrawStyle.Route.allCases, style.route) { value in set { $0.route = value } }
            }
            if model.kinds.contains(.arrow) {
                HStack(spacing: 8) {
                    headMenu("Start", style.startHead) { value in set { $0.startHead = value } }
                    headMenu("End", style.endHead) { value in set { $0.endHead = value } }
                }
            }
            if model.hasText {
                row("Font", DrawStyle.Font.allCases, style.font) { value in set { $0.font = value } }
                row("Size", [16, 20, 28, 40], style.fontSize) { value in set { $0.fontSize = value } }
                row("Align", DrawStyle.Align.allCases, style.align) { value in set { $0.align = value } }
            }
            opacity
            if model.canRotate { angle }
            if model.selectionCount > 0 { arrange }
        }
        .padding(12)
        .frame(width: 196)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drawing Style")
    }

    private func shapeMenu(_ current: DrawElement.Kind) -> some View {
        HStack {
            Text("Shape").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Picker(
                "Shape", selection: Binding(get: { current }, set: { model.board?.convert(to: $0) })
            ) {
                ForEach(DrawElement.Kind.interchangeable, id: \.self) { kind in
                    Label(DrawTool.title(of: kind), systemImage: DrawTool.shape(kind).symbol).tag(kind)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        }
    }

    private func set(_ change: (inout DrawStyle) -> Void) { model.board?.restyle(change) }

    private func section(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            content()
        }
    }

    // MARK: color

    private func swatches(
        selected: String?, isFill: Bool, pick: @escaping (String?) -> Void
    ) -> some View {
        let names: [String?] =
            (isFill ? [nil] : []) + SketchPalette.names.map(Optional.some)
            + (!isFill && model.canDropOutline ? [DrawStyle.noStroke] : [])
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(22), spacing: 7), count: 6), spacing: 6) {
            ForEach(names, id: \.self) { name in
                Button {
                    pick(name)
                } label: {
                    swatch(name, isFill: isFill)
                        .frame(width: 20, height: 20)
                        .overlay {
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .strokeBorder(Color.accentColor, lineWidth: 2)
                                .padding(-3)
                                .opacity(name == selected ? 1 : 0)
                        }
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(name == DrawStyle.noStroke ? "No outline" : name?.capitalized ?? "No fill")
                .accessibilityLabel("\(isFill ? "Fill" : "Stroke"): \(name?.capitalized ?? "None")")
                .accessibilityAddTraits(name == selected ? .isSelected : [])
            }
        }
    }

    @ViewBuilder
    private func swatch(_ name: String?, isFill: Bool) -> some View {
        let variant: ThemeVariant = colorScheme == .dark ? .dark : .light
        let shape = RoundedRectangle(cornerRadius: 5, style: .continuous)
        if let name, name != DrawStyle.noStroke {
            let color =
                isFill
                ? SketchPalette.fill(name, variant: variant) : SketchPalette.stroke(name, variant: variant)
            shape.fill(Color(cgColor: color)).overlay { shape.strokeBorder(.primary.opacity(0.14)) }
        } else {
            shape.strokeBorder(.primary.opacity(0.25))
                .overlay { Image(systemName: "nosign").font(.system(size: 10)).foregroundStyle(.secondary) }
        }
    }

    // MARK: option rows

    private func row<Value: Hashable>(
        _ title: String, _ options: [Value], _ selected: Value, pick: @escaping (Value) -> Void
    ) -> some View {
        HStack(spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            ForEach(options, id: \.self) { option in
                let isOn = option == selected
                Button {
                    pick(option)
                } label: {
                    OptionGlyph(option: AnyHashable(option)).frame(width: 27, height: 22)
                }
                .buttonStyle(PaletteButtonStyle(isOn: isOn))
                .help(OptionGlyph.name(AnyHashable(option)))
                .accessibilityLabel("\(title): \(OptionGlyph.name(AnyHashable(option)))")
                .accessibilityAddTraits(isOn ? .isSelected : [])
            }
        }
    }

    private func headMenu(
        _ title: String, _ selected: DrawStyle.Head, pick: @escaping (DrawStyle.Head) -> Void
    ) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Picker(title, selection: Binding(get: { selected }, set: pick)) {
                ForEach(DrawStyle.Head.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            .labelsHidden()
            .controlSize(.small)
            .accessibilityLabel("\(title) of arrow")
        }
    }

    private var opacity: some View {
        HStack(spacing: 8) {
            Text("Opacity").font(.caption).foregroundStyle(.secondary)
            OpacitySlider(value: style.opacity) { value in set { $0.opacity = value } }
        }
    }

    // MARK: angle

    private var angle: some View {
        HStack(spacing: 2) {
            Text("Angle").font(.caption).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if model.degrees != 0 {
                Button("\(model.degrees)°") { model.board?.straighten() }
                    .buttonStyle(.plain)
                    .font(.caption.monospacedDigit())
                    .padding(.trailing, 4)
                    .help("Straighten")
                    .accessibilityLabel("Angle \(model.degrees) degrees. Straighten")
            }
            action("Rotate left", "rotate.left") { $0.rotate(by: -.pi / 2) }
            action("Rotate right", "rotate.right") { $0.rotate(by: .pi / 2) }
        }
    }

    // MARK: arrange

    private var arrange: some View {
        HStack(spacing: 2) {
            action("Send to back", "square.3.layers.3d.bottom.filled") { $0.reorder(.back) }
            action("Bring to front", "square.3.layers.3d.top.filled") { $0.reorder(.front) }
            if model.isGrouped {
                action("Ungroup", "square.on.square.dashed") { $0.ungroup() }
            } else if model.selectionCount > 1 {
                action("Group", "square.on.square.squareshape.controlhandles") { $0.group() }
            }
            Spacer(minLength: 0)
            action("Duplicate", "plus.square.on.square") { $0.duplicateSelection() }
            action("Delete", "trash") { $0.deleteSelection() }
        }
    }

    private func action(
        _ title: String, _ symbol: String, _ run: @escaping (DrawingBoard) -> Void
    ) -> some View {
        Button {
            if let board = model.board { run(board) }
        } label: {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 28, height: 24)
        }
        .buttonStyle(PaletteButtonStyle())
        .help(title)
        .accessibilityLabel(title)
    }
}

/// Commits once per drag, so sliding is one undo step.
private struct OpacitySlider: View {
    let value: Double
    let commit: (Double) -> Void
    @State private var live: Double?

    var body: some View {
        Slider(
            value: Binding(get: { live ?? value }, set: { live = $0 }), in: 0.1...1
        ) { isEditing in
            if !isEditing, let live {
                commit(live)
                self.live = nil
            }
        }
        .controlSize(.mini)
        .accessibilityLabel("Opacity")
    }
}

/// A tiny picture of one style option.
private struct OptionGlyph: View {
    let option: AnyHashable

    var body: some View {
        switch option.base {
        case let width as Double:
            if width < 10 {
                Capsule().frame(width: 15, height: width)
            } else {
                Text(Self.sizeName(width)).font(.system(size: 11, weight: .medium))
            }
        case let dash as DrawStyle.Dash:
            HandLine(wobble: 0).stroke(
                style: StrokeStyle(
                    lineWidth: 1.6, lineCap: .round,
                    dash: dash == .solid ? [] : dash == .dashed ? [4, 3.5] : [0.1, 3.6])
            ).frame(width: 16, height: 8)
        case let hand as DrawStyle.Sloppiness:
            HandLine(wobble: hand == .clean ? 0 : hand == .sketchy ? 0.45 : 1)
                .stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round)).frame(width: 17, height: 10)
        case let fill as DrawStyle.FillStyle:
            FillGlyph(style: fill).frame(width: 14, height: 14)
        case let rounded as Bool:
            CornerGlyph(rounded: rounded).stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(width: 11, height: 11)
        case let route as DrawStyle.Route:
            RouteGlyph(route: route).stroke(style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .frame(width: 14, height: 11)
        case let font as DrawStyle.Font:
            Text("Aa").font(Font(SketchText.font(DrawStyle(font: font, fontSize: 12)) as NSFont))
        case let align as DrawStyle.Align:
            Image(
                systemName: align == .left
                    ? "text.alignleft" : align == .center ? "text.aligncenter" : "text.alignright"
            ).font(.system(size: 11))
        default: EmptyView()
        }
    }

    static func sizeName(_ size: Double) -> String {
        size < 18 ? "S" : size < 24 ? "M" : size < 34 ? "L" : "XL"
    }

    static func name(_ option: AnyHashable) -> String {
        switch option.base {
        case let width as Double:
            if width < 10 { return width < 1.5 ? "Thin" : width < 3 ? "Medium" : "Bold" }
            return ["S": "Small", "M": "Medium", "L": "Large"][sizeName(width)] ?? "Extra large"
        case let fill as DrawStyle.FillStyle:
            return fill == .hachure ? "Hatched" : fill == .crossHatch ? "Cross-hatched" : "Solid"
        case let rounded as Bool: return rounded ? "Rounded" : "Sharp"
        case let hand as DrawStyle.Sloppiness: return hand.rawValue.capitalized
        case let dash as DrawStyle.Dash: return dash.rawValue.capitalized
        case let route as DrawStyle.Route: return route.rawValue.capitalized
        case let align as DrawStyle.Align: return align.rawValue.capitalized
        case let font as DrawStyle.Font:
            return ["hand": "Handwriting", "sans": "Sans serif", "serif": "Serif"][font.rawValue] ?? "Code"
        default: return ""
        }
    }
}

private struct HandLine: Shape {
    let wobble: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.midY))
        path.addCurve(
            to: CGPoint(x: rect.maxX, y: rect.midY),
            control1: CGPoint(x: rect.minX + rect.width * 0.35, y: rect.midY - rect.height * wobble * 1.3),
            control2: CGPoint(x: rect.minX + rect.width * 0.65, y: rect.midY + rect.height * wobble * 1.3))
        return path
    }
}

private struct FillGlyph: View {
    let style: DrawStyle.FillStyle

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 3)
        shape.stroke(lineWidth: 1.2).background {
            if style == .solid {
                shape.padding(2)
            } else {
                Path { path in
                    for step in stride(from: -10.0, through: 14, by: 4) {
                        path.move(to: CGPoint(x: step, y: 14))
                        path.addLine(to: CGPoint(x: step + 14, y: 0))
                        guard style == .crossHatch else { continue }
                        path.move(to: CGPoint(x: step, y: 0))
                        path.addLine(to: CGPoint(x: step + 14, y: 14))
                    }
                }
                .stroke(lineWidth: 0.9)
                .clipShape(shape)
            }
        }
    }
}

private struct CornerGlyph: Shape {
    let rounded: Bool

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        if rounded {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.midY))
            path.addQuadCurve(
                to: CGPoint(x: rect.midX, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
        } else {
            path.addLine(to: CGPoint(x: rect.minX, y: rect.minY))
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        return path
    }
}

private struct RouteGlyph: Shape {
    let route: DrawStyle.Route

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        let end = CGPoint(x: rect.maxX, y: rect.minY)
        switch route {
        case .straight: path.addLine(to: end)
        case .curved:
            path.addCurve(
                to: end, control1: CGPoint(x: rect.midX, y: rect.maxY),
                control2: CGPoint(x: rect.midX, y: rect.minY))
        case .elbow:
            path.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addLine(to: end)
        }
        return path
    }
}
