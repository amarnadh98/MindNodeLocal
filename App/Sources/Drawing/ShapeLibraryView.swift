import MapRender
import SwiftUI

/// The "My Shapes" popover: click a shape to place it.
struct ShapeLibraryView: View {
    let model: DrawingModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var renaming: SavedShape?
    @State private var newName = ""

    private static let cell = CGSize(width: 84, height: 60)
    private var library: ShapeLibrary { model.library }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("My Shapes").font(.headline)
                Spacer()
                Button("Import…") { model.importShapes?() }
                    .help("Add the shapes of an Excalidraw library file")
                Button("Save Selection") { model.saveShape?() }
                    .disabled(model.selectionCount == 0)
                    .help("Keep the selected drawings for later")
            }
            .controlSize(.small)
            if library.shapes.isEmpty {
                Text("Select something you have drawn and save it here to use it again in any document.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, minHeight: 80)
                    .multilineTextAlignment(.center)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(96), spacing: 6), count: 3), spacing: 6) {
                        ForEach(library.shapes) { cell($0) }
                    }
                }
                .frame(maxHeight: 320)
                .fixedSize(horizontal: false, vertical: library.shapes.count <= 9)
            }
        }
        .padding(14)
        .frame(width: 328)
        .alert(
            "Rename Shape", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })
        ) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let renaming { attempt { try library.rename(renaming.id, to: newName) } }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func cell(_ shape: SavedShape) -> some View {
        Button {
            model.insertShape?(shape)
        } label: {
            VStack(spacing: 4) {
                if let image = library.thumbnail(
                    of: shape, size: Self.cell, variant: colorScheme == .dark ? .dark : .light)
                {
                    Image(decorative: image, scale: 2).frame(width: Self.cell.width, height: Self.cell.height)
                }
                Text(shape.name).font(.caption).lineLimit(1).truncationMode(.tail)
            }
            .padding(6)
            .frame(width: 96)
        }
        .buttonStyle(PaletteButtonStyle())
        .help(shape.name)
        .accessibilityLabel("Insert \(shape.name)")
        .contextMenu {
            Button("Rename…") {
                newName = shape.name
                renaming = shape
            }
            Button("Move to Trash", role: .destructive) { attempt { try library.remove(shape.id) } }
        }
    }

    private func attempt(_ work: () throws -> Void) {
        do { try work() } catch { NSApp.presentError(error) }
    }
}
