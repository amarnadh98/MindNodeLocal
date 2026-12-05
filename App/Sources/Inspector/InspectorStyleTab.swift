import MapCore
import MapRender
import SwiftUI

/// F-STY-2/F-STY-3: the context-aware Style tab. The canvas selection
/// picks the section set: Node (shape, fill, border, corner radius,
/// padding, shadow, width), Text (font size/weight/color, alignment) and
/// Branch (the connector into the node, ADR-0011 — disabled for a
/// selection that includes a root) for a node selection; Label, Color,
/// Width, Dash, Arrowheads and Curve/Straight for a connection; Fill
/// Tint, Stroke, Width, Padding and Title for a boundary (F-REL-1/2).
/// Overridden properties carry the dot + "Reset to theme"; every pick is
/// one `MapStore` command (one undo step), and multi-selection edits
/// apply to every selected object.
struct InspectorStyleTab: View {
    @ObservedObject var model: InspectorModel

    /// The relation text fields' local drafts: a commit (Return) is one
    /// command, never one per keystroke.
    @State private var connectionLabel = ""
    @State private var boundaryTitle = ""

    private var palette: [String] {
        BuiltInThemes.theme(id: model.themeID).light.palette
    }

    private var branchControlsDisabled: Bool {
        !model.hasSelection || model.selectionIncludesRoot
    }

    var body: some View {
        switch model.selectionKind {
        case .connection:
            connectionForm
        case .boundary:
            boundaryForm
        case .nodes:
            nodeForm
        case .none:
            emptyState
        }
    }

    private var nodeForm: some View {
        Form {
            nodeSection
            textSection
            branchSection
            widthSection
        }
        .formStyle(.grouped)
    }

    private var emptyState: some View {
        VStack {
            Spacer()
            Text("Select a node, connection or boundary to style it")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)
                .accessibilityLabel("Select a node, connection or boundary to style it")
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: node section (F-STY-1 shapes)

    /// ADR-0037's Box|Line control: the discoverable two-way shape
    /// choice, above the full shape list. One `setStyle` command per
    /// pick over the whole selection (through `model.onStylePatch`,
    /// the same route every row takes); a mixed selection lights no
    /// segment.
    private var shapeClassRow: some View {
        let isBox = model.selectionShapeClass
        return InspectorRow(
            title: "Box or Line", key: .shape,
            overridden: model.isOverridden(.shape),
            mixed: model.selectionShapeClassMixed,
            onReset: { reset(.shape) },
            control: {
                Picker(
                    "Box or Line",
                    selection: Binding<Int?>(
                        get: { isBox.map { $0 ? 1 : 0 } },
                        set: { tag in
                            guard let tag else { return }
                            apply(.shape, tag == 1 ? NodeShape.roundedRect : .underline)
                        })
                ) {
                    Text("Box").tag(Int?(1))
                    Text("Line").tag(Int?(0))
                }
                .pickerStyle(.segmented)
                .fixedSize()
                .accessibilityLabel("Node shape")
                .accessibilityValue(isBox == nil ? "Mixed" : (isBox! ? "Box" : "Line"))
            })
    }

    private var nodeSection: some View {
        Section("Node") {
            shapeClassRow
            shapeRow
            ColorPickerRow(
                title: "Fill",
                currentHex: model.value(.fill) { $0.fill == "none" ? nil : $0.fill },
                overridden: model.isOverridden(.fill),
                mixed: model.isMixed(.fill) { $0.fill },
                palette: palette,
                noneAllowed: true,
                onPick: { hex in
                    recordColor(hex)
                    apply(.fill, hex ?? "none")
                },
                onReset: { reset(.fill) })
            ColorPickerRow(
                title: "Border",
                currentHex: model.value(.borderColor) { $0.borderColor },
                overridden: model.isOverridden(.borderColor),
                mixed: model.isMixed(.borderColor) { $0.borderColor },
                palette: palette,
                noneAllowed: false,
                onPick: { hex in
                    recordColor(hex)
                    if let hex { apply(.borderColor, hex) }
                },
                onReset: { reset(.borderColor) })
            numberRow("Border Width", key: .borderWidth, range: 0...20) { apply(.borderWidth, $0) }
            toggleRow(
                "Dashed Border", key: .borderDash,
                current: model.value(.borderDash) { $0.borderDash },
                set: { apply(.borderDash, $0) })
            numberRow("Corner Radius", key: .cornerRadius, range: 0...40) { apply(.cornerRadius, $0) }
            numberRow("Padding", key: .padding, range: 0...40) { apply(.padding, $0) }
            pickerRow(
                "Shadow", key: .shadow,
                selection: model.value(.shadow) { $0.shadow },
                all: MapCore.ShadowStyle.allCases,
                label: { $0.rawValue.capitalized },
                set: { apply(.shadow, $0) })
        }
    }

    private var shapeRow: some View {
        pickerRow(
            "Shape", key: .shape,
            selection: model.value(.shape) { $0.shape },
            all: NodeShape.allCases,
            label: { Self.shapeName($0) },
            set: { apply(.shape, $0) })
    }

    static func shapeName(_ shape: NodeShape) -> String {
        switch shape {
        case .roundedRect: "Rounded Rect"
        case .underline: "Underline"
        case .none: "Text Only"
        default: shape.rawValue.capitalized
        }
    }

    // MARK: text section

    private var textSection: some View {
        Section("Text") {
            numberRow("Font Size", key: .fontSize, range: 8...72) { apply(.fontSize, $0) }
            pickerRow(
                "Weight", key: .fontWeight,
                selection: model.value(.fontWeight) { $0.fontWeight },
                all: [0.0, 0.23, 0.3, 0.4],
                label: { Self.weightName($0) },
                set: { apply(.fontWeight, $0) })
            toggleRow(
                "Italic", key: .fontItalic,
                current: model.value(.fontItalic) { $0.fontItalic },
                set: { apply(.fontItalic, $0) })
            ColorPickerRow(
                title: "Text Color",
                currentHex: model.value(.textColor) { $0.textColor },
                overridden: model.isOverridden(.textColor),
                mixed: model.isMixed(.textColor) { $0.textColor },
                palette: palette,
                noneAllowed: false,
                onPick: { hex in
                    recordColor(hex)
                    if let hex { apply(.textColor, hex) }
                },
                onReset: { reset(.textColor) })
            pickerRow(
                "Alignment", key: .alignment,
                selection: model.value(.alignment) { $0.alignment },
                all: ["left", "center", "right"],
                label: { $0.capitalized },
                set: { apply(.alignment, $0) })
        }
    }

    static func weightName(_ weight: Double) -> String {
        switch weight {
        case ..<0.1: "Regular"
        case ..<0.27: "Medium"
        case ..<0.35: "Semibold"
        default: "Bold"
        }
    }

    // MARK: branch section (ADR-0011: the connector INTO the node)

    private var branchSection: some View {
        Section("Branch") {
            if branchControlsDisabled {
                Text(
                    model.selectionIncludesRoot
                        ? "Roots have no incoming branch." : "Select a node to style its branch."
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                ColorPickerRow(
                    title: "Branch Color",
                    currentHex: model.value(.branchColor) { $0.branchColor },
                    overridden: model.isOverridden(.branchColor),
                    mixed: model.isMixed(.branchColor) { $0.branchColor },
                    palette: palette,
                    noneAllowed: false,
                    onPick: { hex in
                        recordColor(hex)
                        if let hex { apply(.branchColor, hex) }
                    },
                    onReset: { reset(.branchColor) })
                numberRow("Branch Width", key: .branchWidth, range: 0.5...24) { apply(.branchWidth, $0) }
                numberRow("Taper", key: .branchTaper, range: 0...12) { apply(.branchTaper, $0) }
                pickerRow(
                    "Line Style", key: .branchLineStyle,
                    selection: model.value(.branchLineStyle) { $0.branchLineStyle },
                    all: BranchLineStyle.allCases.map(\.rawValue),
                    label: { $0.capitalized },
                    set: { apply(.branchLineStyle, $0) })
            }
        }
    }

    // MARK: width section

    private var widthSection: some View {
        Section("Node Width") {
            numberRow("Minimum", key: .minWidth, range: 0...400) { apply(.minWidth, $0) }
            numberRow("Maximum", key: .maxWidth, range: 40...800) { apply(.maxWidth, $0) }
        }
    }

    // MARK: connection section (F-REL-1)

    /// The theme's connection defaults — the values the controls show
    /// when a field has no override of its own.
    private var connectionBase: ThemeConnectionStyle {
        BuiltInThemes.theme(id: model.themeID).connection
    }

    private var connectionStyle: ConnectionStyle? {
        model.selectedConnection?.style
    }

    private var connectionForm: some View {
        let style = connectionStyle
        let single = model.selectedConnections.count == 1
        return Form {
            Section("Connection") {
                if single {
                    TextField("Label", text: $connectionLabel)
                        .onSubmit { model.onConnectionLabel?(connectionLabel) }
                        .accessibilityLabel("Connection label")
                        .accessibilityHint("Press Return to apply")
                    ColorPickerRow(
                        title: "Color",
                        currentHex: style?.color ?? connectionBase.color,
                        overridden: style?.color != nil,
                        mixed: false,
                        palette: palette,
                        noneAllowed: false,
                        onPick: { hex in
                            guard let hex else { return }
                            recordColor(hex)
                            updateConnectionStyle { $0.color = hex }
                        },
                        onReset: { updateConnectionStyle { $0.color = nil } })
                    relationNumberRow(
                        "Width",
                        value: style?.width ?? connectionBase.width,
                        overridden: style?.width != nil,
                        range: 0.5...8,
                        step: 0.5,
                        onReset: { updateConnectionStyle { $0.width = nil } },
                        set: { width in updateConnectionStyle { $0.width = width } })
                    relationToggleRow(
                        "Dashed",
                        value: style?.dash ?? connectionBase.dash,
                        overridden: style?.dash != nil,
                        onReset: { updateConnectionStyle { $0.dash = nil } },
                        set: { on in updateConnectionStyle { $0.dash = on } })
                    relationPickerRow(
                        "Arrowheads",
                        value: style?.arrowheads ?? (connectionBase.arrowEnd ? .end : .none),
                        all: Arrowheads.allCases,
                        label: Self.arrowheadsName,
                        overridden: style?.arrowheads != nil,
                        onReset: { updateConnectionStyle { $0.arrowheads = nil } },
                        set: { value in updateConnectionStyle { $0.arrowheads = value } })
                    relationPickerRow(
                        "Line",
                        value: style?.lineStyle ?? .curve,
                        all: ConnectionLineStyle.allCases,
                        label: Self.connectionLineName,
                        overridden: style?.lineStyle != nil,
                        onReset: { updateConnectionStyle { $0.lineStyle = nil } },
                        set: { value in updateConnectionStyle { $0.lineStyle = value } })
                    Button("Reset to Theme") {
                        model.onConnectionStyle?(nil)
                    }
                    .controlSize(.small)
                    .disabled(style == nil)
                    .accessibilityLabel("Reset connection style to the theme")
                } else {
                    Text(
                        "\(model.selectedConnections.count) connections selected — select one to style it."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { connectionLabel = model.selectedConnection?.label ?? "" }
        .onChange(of: model.selectedConnection?.id) { _, _ in
            connectionLabel = model.selectedConnection?.label ?? ""
        }
        .onChange(of: model.selectedConnection?.label) { _, label in
            connectionLabel = label ?? ""
        }
    }

    static func arrowheadsName(_ value: Arrowheads) -> String {
        switch value {
        case .none: "None"
        case .start: "Start"
        case .end: "End"
        case .both: "Both"
        }
    }

    static func connectionLineName(_ value: ConnectionLineStyle) -> String {
        value == .curve ? "Curved" : "Straight"
    }

    // MARK: boundary section (F-REL-2)

    private var boundaryBase: ThemeBoundaryStyle {
        BuiltInThemes.theme(id: model.themeID).boundary
    }

    private var boundaryStyle: ConnectionStyle? {
        model.selectedBoundary?.style
    }

    private var boundaryForm: some View {
        let style = boundaryStyle
        let single = model.selectedBoundaries.count == 1
        return Form {
            Section("Boundary") {
                if single {
                    TextField("Title", text: $boundaryTitle)
                        .onSubmit { model.onBoundaryTitle?(boundaryTitle) }
                        .accessibilityLabel("Boundary title")
                        .accessibilityHint("Press Return to apply")
                    ColorPickerRow(
                        title: "Fill Tint",
                        currentHex: style?.fillColor ?? boundaryBase.fillColor,
                        overridden: style?.fillColor != nil,
                        mixed: false,
                        palette: palette,
                        noneAllowed: false,
                        onPick: { hex in
                            guard let hex else { return }
                            recordColor(hex)
                            updateBoundaryStyle { $0.fillColor = hex }
                        },
                        onReset: { updateBoundaryStyle { $0.fillColor = nil } })
                    ColorPickerRow(
                        title: "Stroke",
                        currentHex: style?.color ?? boundaryBase.strokeColor,
                        overridden: style?.color != nil,
                        mixed: false,
                        palette: palette,
                        noneAllowed: false,
                        onPick: { hex in
                            guard let hex else { return }
                            recordColor(hex)
                            updateBoundaryStyle { $0.color = hex }
                        },
                        onReset: { updateBoundaryStyle { $0.color = nil } })
                    relationNumberRow(
                        "Stroke Width",
                        value: style?.width ?? 1,
                        overridden: style?.width != nil,
                        range: 0.5...6,
                        step: 0.5,
                        onReset: { updateBoundaryStyle { $0.width = nil } },
                        set: { width in updateBoundaryStyle { $0.width = width } })
                    relationNumberRow(
                        "Padding",
                        value: style?.padding ?? boundaryBase.padding,
                        overridden: style?.padding != nil,
                        range: 0...48,
                        step: 1,
                        onReset: { updateBoundaryStyle { $0.padding = nil } },
                        set: { padding in updateBoundaryStyle { $0.padding = padding } })
                    Button("Reset to Theme") {
                        model.onBoundaryStyle?(nil)
                    }
                    .controlSize(.small)
                    .disabled(style == nil)
                    .accessibilityLabel("Reset boundary style to the theme")
                } else {
                    Text(
                        "\(model.selectedBoundaries.count) boundaries selected — select one to style it."
                    )
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { boundaryTitle = model.selectedBoundary?.title ?? "" }
        .onChange(of: model.selectedBoundary?.id) { _, _ in
            boundaryTitle = model.selectedBoundary?.title ?? ""
        }
        .onChange(of: model.selectedBoundary?.title) { _, title in
            boundaryTitle = title ?? ""
        }
    }

    /// One connection style pick: merge into the stored record, passing
    /// nil when every field is cleared (back to the theme).
    private func updateConnectionStyle(_ mutate: (inout ConnectionStyle) -> Void) {
        var style = connectionStyle ?? ConnectionStyle()
        mutate(&style)
        model.onConnectionStyle?(style == ConnectionStyle() ? nil : style)
    }

    /// The boundary twin of `updateConnectionStyle`.
    private func updateBoundaryStyle(_ mutate: (inout ConnectionStyle) -> Void) {
        var style = boundaryStyle ?? ConnectionStyle()
        mutate(&style)
        model.onBoundaryStyle?(style == ConnectionStyle() ? nil : style)
    }

    // MARK: generic rows

    /// A picker row: shows the shared value, or "Mixed" when the
    /// selection disagrees. Picking performs one command for all
    /// selected nodes.
    private func pickerRow<T: Equatable>(
        _ title: String, key: NodeStyleKey,
        selection: T?, all: [T], label: @escaping (T) -> String, set: @escaping (T) -> Void
    ) -> some View {
        let mixed = model.isPresenceMixed(key) || selection == nil && model.hasSelection
        return InspectorRow(
            title: title, key: key,
            overridden: model.isOverridden(key),
            mixed: mixed,
            onReset: { reset(key) },
            control: {
                Menu {
                    ForEach(Array(all.enumerated()), id: \.offset) { _, value in
                        Button(label(value)) { set(value) }
                    }
                } label: {
                    HStack {
                        Text(selection.map(label) ?? "—")
                            .foregroundStyle(selection == nil ? Color.secondary : Color.primary)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(title)
                .accessibilityValue(selection.map(label) ?? "Mixed")
            }
        )
    }

    private func numberRow(
        _ title: String, key: NodeStyleKey, range: ClosedRange<Double>, set: @escaping (Double) -> Void
    ) -> some View {
        let current = model.value(key) { $0.number(forKey: key) }
        return InspectorRow(
            title: title, key: key,
            overridden: model.isOverridden(key),
            mixed: current == nil,
            onReset: { reset(key) },
            control: {
                Stepper(
                    value: Binding(
                        get: { current ?? range.lowerBound },
                        set: { set($0) }),
                    in: range
                ) {
                    Text(current.map { String(format: "%.0f", $0) } ?? "Mixed")
                        .frame(width: 48, alignment: .trailing)
                        .foregroundStyle(current == nil ? Color.secondary : Color.primary)
                }
                .accessibilityLabel(title)
                .accessibilityValue(current.map { String(format: "%.0f", $0) } ?? "Mixed")
            }
        )
    }

    /// A relation style row (connections and boundaries are not nodes,
    /// so there is no `NodeStyleKey` to pass): the same override dot +
    /// per-field reset contract as the node rows.
    private func relationNumberRow(
        _ title: String, value: Double, overridden: Bool, range: ClosedRange<Double>,
        step: Double, onReset: @escaping () -> Void, set: @escaping (Double) -> Void
    ) -> some View {
        InspectorRow(
            title: title,
            overridden: overridden,
            mixed: false,
            onReset: onReset,
            control: {
                Stepper(
                    value: Binding(get: { value }, set: set), in: range, step: step
                ) {
                    Text(String(format: step < 1 ? "%.1f" : "%.0f", value))
                        .frame(width: 48, alignment: .trailing)
                }
                .accessibilityLabel(title)
                .accessibilityValue(String(format: "%.1f", value))
            })
    }

    private func relationToggleRow(
        _ title: String, value: Bool, overridden: Bool,
        onReset: @escaping () -> Void, set: @escaping (Bool) -> Void
    ) -> some View {
        InspectorRow(
            title: title,
            overridden: overridden,
            mixed: false,
            onReset: onReset,
            control: {
                Toggle(
                    title,
                    isOn: Binding(get: { value }, set: set)
                )
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityValue(value ? "On" : "Off")
            })
    }

    private func relationPickerRow<T: Equatable>(
        _ title: String, value: T, all: [T], label: @escaping (T) -> String,
        overridden: Bool, onReset: @escaping () -> Void, set: @escaping (T) -> Void
    ) -> some View {
        InspectorRow(
            title: title,
            overridden: overridden,
            mixed: false,
            onReset: onReset,
            control: {
                Menu {
                    ForEach(Array(all.enumerated()), id: \.offset) { _, option in
                        Button(label(option)) { set(option) }
                    }
                } label: {
                    HStack {
                        Text(label(value))
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel(title)
                .accessibilityValue(label(value))
            })
    }

    private func toggleRow(
        _ title: String, key: NodeStyleKey, current: Bool?, set: @escaping (Bool) -> Void
    ) -> some View {
        InspectorRow(
            title: title, key: key,
            overridden: model.isOverridden(key),
            mixed: model.isPresenceMixed(key),
            onReset: { reset(key) },
            control: {
                Toggle(
                    title,
                    isOn: Binding(
                        get: { current ?? false },
                        set: { set($0) })
                )
                .labelsHidden()
                .accessibilityLabel(title)
                .accessibilityValue(current.map { $0 ? "On" : "Off" } ?? "Mixed")
            }
        )
    }

    // MARK: command routing (one MapStore command per interaction)

    private func apply(_ key: NodeStyleKey, _ raw: String) {
        model.onStylePatch?(NodeStylePatch(field: key, string: raw))
    }

    private func apply(_ key: NodeStyleKey, _ value: Double) {
        model.onStylePatch?(NodeStylePatch(field: key, number: value))
    }

    private func apply(_ key: NodeStyleKey, _ value: Bool) {
        model.onStylePatch?(NodeStylePatch(field: key, bool: value))
    }
    private func apply(_ key: NodeStyleKey, _ shape: NodeShape) {
        model.onStylePatch?(NodeStylePatch(shape: shape))
    }

    private func apply(_ key: NodeStyleKey, _ shadow: MapCore.ShadowStyle) {
        model.onStylePatch?(NodeStylePatch(shadow: shadow))
    }

    private func reset(_ key: NodeStyleKey) {
        model.onResetKeys?([key])
    }

    private func recordColor(_ hex: String?) {
        if let hex {
            DocumentPreferences.noteColorPick(hex)
        }
    }
}

extension NodeStylePatch {
    fileprivate init(field: NodeStyleKey, string: String) {
        self.init()
        switch field {
        case .fill: fill = string
        case .borderColor: borderColor = string
        case .textColor: textColor = string
        case .branchColor: branchColor = string
        case .alignment: alignment = string
        case .branchLineStyle: branchLineStyle = string
        default: break
        }
    }

    fileprivate init(field: NodeStyleKey, number: Double) {
        self.init()
        switch field {
        case .borderWidth: borderWidth = number
        case .cornerRadius: cornerRadius = number
        case .padding: padding = number
        case .fontSize: fontSize = number
        case .fontWeight: fontWeight = number
        case .branchWidth: branchWidth = number
        case .branchTaper: branchTaper = number
        case .minWidth: minWidth = number
        case .maxWidth: maxWidth = number
        default: break
        }
    }

    fileprivate init(field: NodeStyleKey, bool: Bool) {
        self.init()
        switch field {
        case .borderDash: borderDash = bool
        case .fontItalic: fontItalic = bool
        default: break
        }
    }

    fileprivate func number(forKey key: NodeStyleKey) -> Double? {
        switch key {
        case .borderWidth: borderWidth
        case .cornerRadius: cornerRadius
        case .padding: padding
        case .fontSize: fontSize
        case .fontWeight: fontWeight
        case .branchWidth: branchWidth
        case .branchTaper: branchTaper
        case .minWidth: minWidth
        case .maxWidth: maxWidth
        default: nil
        }
    }
}
