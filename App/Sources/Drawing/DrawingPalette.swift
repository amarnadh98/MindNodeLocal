import CanvasKit
import MapCore
import SwiftUI

/// The floating tool strip (ADR-0049). One click picks a tool for one
/// element; a double-click (or ⇧ + its letter) keeps it.
struct DrawingPalette: View {
    /// How much fits; what does not is in the menu at the end.
    enum Room: CaseIterable { case full, some, little }

    let model: DrawingModel
    var room = Room.full
    @State private var showsLibrary = false

    var body: some View {
        HStack(spacing: 2) {
            button(.select)
            if room != .little {
                button(.hand)
                separator
                ForEach(DrawingModel.mainShapes, id: \.self) { button(.shape($0)) }
                button(.shape(model.extraShape))
                moreShapes
                separator
            } else {
                button(.shape(.rectangle))
            }
            button(.arrow)
            if room == .full { button(.line) }
            if room != .little {
                button(.pen)
                separator
            }
            button(.text)
            if room == .full {
                button(.shape(.note))
                button(.shape(.frame))
                pictureButton
                libraryButton
                separator
            }
            if room != .little { button(.eraser) }
            if room != .full { overflow }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 5)
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Drawing Tools")
    }

    private var separator: some View {
        Divider().frame(height: 18).padding(.horizontal, 4)
    }

    private func button(_ tool: DrawTool) -> some View {
        let isOn = model.tool == tool
        return Button {
            // A second click on the tool in hand keeps it for good.
            model.board?.setTool(tool, locked: isOn && !model.isLocked)
        } label: {
            Image(systemName: tool.symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 28)
                .overlay(alignment: .bottomTrailing) {
                    if isOn, model.isLocked, tool != .select, tool != .hand {
                        Image(systemName: "lock.fill").font(.system(size: 7)).padding(3)
                    }
                }
        }
        .buttonStyle(PaletteButtonStyle(isOn: isOn))
        .help(Self.help(tool))
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var pictureButton: some View {
        Button {
            NSApp.sendAction(#selector(DocumentWindowController.insertPictureAction(_:)), to: nil, from: nil)
        } label: {
            Image(systemName: "photo")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 28)
        }
        .buttonStyle(PaletteButtonStyle())
        .help("Picture — or drop or paste one")
        .accessibilityLabel("Insert Picture")
    }

    private var libraryButton: some View {
        Button {
            showsLibrary.toggle()
        } label: {
            Image(systemName: "square.grid.2x2")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 30, height: 28)
        }
        .buttonStyle(PaletteButtonStyle())
        .help("My Shapes — drawings you keep for reuse")
        .accessibilityLabel("My Shapes")
        .popover(isPresented: $showsLibrary, arrowEdge: .bottom) { ShapeLibraryView(model: model) }
    }

    private var overflow: some View {
        let tools: [DrawTool] =
            room == .some
            ? [.line, .shape(.note), .shape(.frame)]
            : [.hand] + (DrawingModel.mainShapes.dropFirst() + DrawingModel.extraShapes).map { .shape($0) }
                + [.line, .pen, .shape(.note), .shape(.frame), .eraser]
        return Menu {
            ForEach(tools, id: \.self) { tool in
                Button(tool.title, systemImage: tool.symbol) { model.board?.setTool(tool) }
            }
            Divider()
            Button("Picture…", systemImage: "photo") {
                NSApp.sendAction(#selector(DocumentWindowController.insertPictureAction(_:)), to: nil, from: nil)
            }
            Button("My Shapes", systemImage: "square.grid.2x2") { showsLibrary = true }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .medium)).frame(width: 30, height: 28)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .help("More tools")
        .accessibilityLabel("More Tools")
        .popover(isPresented: $showsLibrary, arrowEdge: .bottom) { ShapeLibraryView(model: model) }
    }

    private var moreShapes: some View {
        Menu {
            ForEach(DrawingModel.extraShapes, id: \.self) { kind in
                let tool = DrawTool.shape(kind)
                Button(tool.title, systemImage: tool.symbol) { model.board?.setTool(tool) }
            }
        } label: {
            Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .frame(width: 16, height: 28)
        .help("More shapes")
        .accessibilityLabel("More Shapes")
    }

    static func help(_ tool: DrawTool) -> String {
        guard let key = tool.key?.uppercased() else { return tool.title }
        switch tool {
        case .select, .hand, .eraser: return "\(tool.title) — \(key)"
        default: return "\(tool.title) — \(key) (click again to keep the tool)"
        }
    }
}

/// A flat icon button: tinted while on, a soft wash under the pointer.
struct PaletteButtonStyle: ButtonStyle {
    var isOn = false
    @State private var isHovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(
                        isOn
                            ? AnyShapeStyle(Color.accentColor)
                            : AnyShapeStyle(.primary.opacity(isHovering ? 0.09 : 0)))
            }
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Rectangle())
            .onHover { isHovering = $0 }
            .focusable(false)
    }
}
