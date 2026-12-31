import AppKit
import CanvasKit
import MapCore

/// The Draw menu (ADR-0049): every palette tool and arrangement, so the
/// whole hand-drawn layer is reachable without the pointer (§14.1).
extension AppDelegate {
    func drawMenuItem() -> NSMenuItem {
        let tools = DrawTool.all.enumerated().map { index, tool in
            let entry = item(
                tool.title, #selector(DocumentWindowController.pickDrawToolAction(_:)), "", tag: index)
            entry.image = NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil)
            // Letters work while no node is selected; as real menu keys
            // they would swallow typing everywhere.
            if let key = tool.key { entry.badge = NSMenuItemBadge(string: key.uppercased()) }
            return entry
        }
        return menu(
            "Draw",
            tools + [
                .separator(),
                item("Insert Picture…", #selector(DocumentWindowController.insertPictureAction(_:)), ""),
                starterMenuItem(),
                item("Save to My Shapes", #selector(DocumentWindowController.saveShapeAction(_:)), ""),
                .separator(),
                item("Edit Text", #selector(DocumentWindowController.editDrawingTextAction(_:)), ""),
                linkedShapeMenuItem(),
                changeShapeMenuItem(),
                rotateMenuItem(),
                arrangeMenuItem(),
                alignMenuItem(),
                .separator(),
                item(
                    "Group", #selector(DocumentWindowController.groupDrawingsAction(_:)), "g",
                    modifiers: [.command, .control]),
                item(
                    "Ungroup", #selector(DocumentWindowController.ungroupDrawingsAction(_:)), "G",
                    modifiers: [.command, .control, .shift]),
                .separator(),
                item("Lock Selection", #selector(DocumentWindowController.lockDrawingsAction(_:)), ""),
                item("Unlock All", #selector(DocumentWindowController.unlockDrawingsAction(_:)), ""),
            ])
    }

    private func starterMenuItem() -> NSMenuItem {
        menu(
            "Insert Diagram",
            DiagramStarter.all.enumerated().map { index, starter in
                item(
                    starter.title, #selector(DocumentWindowController.insertStarterAction(_:)), "", tag: index)
            } + [
                .separator(),
                item("Mermaid from Clipboard", #selector(DocumentWindowController.insertMermaidAction(_:)), ""),
            ])
    }

    private func linkedShapeMenuItem() -> NSMenuItem {
        menu(
            "Add Linked Shape",
            zip(DrawingBoard.Side.allCases, [("Right", "⌘→"), ("Below", "⌘↓"), ("Left", "⌘←"), ("Above", "⌘↑")]).map {
                side, words in
                let entry = item(
                    words.0, #selector(DocumentWindowController.addLinkedShapeAction(_:)), "", tag: side.rawValue)
                // The canvas takes these itself: with a node selected they
                // reorder it, and in text they move the caret.
                entry.badge = NSMenuItemBadge(string: words.1)
                return entry
            })
    }

    private func changeShapeMenuItem() -> NSMenuItem {
        menu(
            "Change Shape",
            DrawElement.Kind.interchangeable.enumerated().map { index, kind in
                let entry = item(
                    DrawTool.title(of: kind),
                    #selector(DocumentWindowController.changeDrawingShapeAction(_:)), "", tag: index)
                entry.image = NSImage(
                    systemSymbolName: DrawTool.shape(kind).symbol, accessibilityDescription: nil)
                return entry
            })
    }

    private func rotateMenuItem() -> NSMenuItem {
        let action = #selector(DocumentWindowController.rotateDrawingsAction(_:))
        return menu(
            "Rotate",
            [
                item("Right 90°", action, "", tag: 90),
                item("Left 90°", action, "", tag: -90),
                item("Right 15°", action, "", tag: 15),
                item("Left 15°", action, "", tag: -15),
                .separator(),
                item("Straighten", #selector(DocumentWindowController.straightenDrawingsAction(_:)), ""),
            ])
    }

    private func arrangeMenuItem() -> NSMenuItem {
        let action = #selector(DocumentWindowController.arrangeDrawingAction(_:))
        return menu(
            "Arrange",
            [
                item("Bring to Front", action, "]", modifiers: [.command, .option], tag: 0),
                item("Bring Forward", action, "]", tag: 1),
                item("Send Backward", action, "[", tag: 2),
                item("Send to Back", action, "[", modifiers: [.command, .option], tag: 3),
            ])
    }

    private func alignMenuItem() -> NSMenuItem {
        let names = [
            "Left Edges", "Horizontal Centers", "Right Edges", "Top Edges", "Vertical Centers",
            "Bottom Edges", "Distribute Horizontally", "Distribute Vertically",
        ]
        return menu(
            "Align",
            zip(DrawingBoard.Alignment.allCases, names).map { how, name in
                item(
                    name, #selector(DocumentWindowController.alignDrawingsAction(_:)), "", tag: how.rawValue)
            })
    }
}
