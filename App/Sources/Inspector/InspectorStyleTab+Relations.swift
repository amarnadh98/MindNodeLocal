import MapCore
import MapRender
import SwiftUI

/// The relation contexts of the Style tab (F-REL-1/2, ADR-0040): the
/// connection section and the boundary section, plus the rows they
/// share. A relation is not a node, so these rows carry their own
/// override dot + per-field reset contract instead of a `NodeStyleKey`.
/// Every pick is one `MapStore` command through the model's closures.
extension InspectorStyleTab {
    // MARK: connection section (F-REL-1)

    /// The theme's connection defaults — the values the controls show
    /// when a field has no override of its own.
    private var connectionBase: ThemeConnectionStyle {
        BuiltInThemes.theme(id: model.themeID).connection
    }

    private var connectionStyle: ConnectionStyle? {
        model.selectedConnection?.style
    }

    var connectionForm: some View {
        let style = connectionStyle
        let single = model.selectedConnections.count == 1
        return Form {
            Section("Connection") {
                if single {
                    TextField("Label", text: $connectionLabel)
                        .focused($connectionFieldFocused)
                        .onSubmit { model.onConnectionLabel?(connectionLabel) }
                        .onExitCommand { connectionLabel = model.selectedConnection?.label ?? "" }
                        .onChange(of: connectionFieldFocused) { _, focused in
                            if !focused { connectionLabel = model.selectedConnection?.label ?? "" }
                        }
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

    var boundaryForm: some View {
        let style = boundaryStyle
        let single = model.selectedBoundaries.count == 1
        return Form {
            Section("Boundary") {
                if single {
                    TextField("Title", text: $boundaryTitle)
                        .focused($boundaryFieldFocused)
                        .onSubmit { model.onBoundaryTitle?(boundaryTitle) }
                        .onExitCommand { boundaryTitle = model.selectedBoundary?.title ?? "" }
                        .onChange(of: boundaryFieldFocused) { _, focused in
                            if !focused { boundaryTitle = model.selectedBoundary?.title ?? "" }
                        }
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

    // MARK: relation rows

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
}
