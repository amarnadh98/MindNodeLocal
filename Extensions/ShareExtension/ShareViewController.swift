import AppKit
import Foundation
import MapAutomation

/// The Share extension's sheet (SPEC §5.16 F-INT-6, ADR-0044): an optional
/// title, a destination ("New map" or "Inbox map"), and one button. It
/// never opens or edits a document — it writes one `StoredShare` to the
/// transfer pasteboard and asks the app to apply it through the same
/// command layer every other capture uses.
final class ShareViewController: NSViewController {
    private static let destinationDefaultsKey = "ShareExtensionDestination"

    private var reading: ShareItemReader.Reading?
    /// The context handed to `beginRequest(with:)` (the AppKit-set
    /// `extensionContext` is a fallback).
    private var requestContext: NSExtensionContext?

    private let titleField = NSTextField()
    private let destinationPopup = NSPopUpButton()
    private let summaryLabel = NSTextField(labelWithString: "Reading the shared item…")
    private let errorLabel = NSTextField(labelWithString: "")
    private let addButton = NSButton()

    // MARK: lifecycle

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 196))
        preferredContentSize = NSSize(width: 360, height: 196)

        let heading = NSTextField(labelWithString: "Add to Arbor")
        heading.font = .systemFont(ofSize: 13, weight: .semibold)

        titleField.placeholderString = "Title (optional)"
        titleField.controlSize = .regular
        titleField.setAccessibilityLabel("Title")
        titleField.target = self
        titleField.action = #selector(addAction(_:))

        destinationPopup.addItems(withTitles: ["New map", "Inbox map"])
        destinationPopup.setAccessibilityLabel("Destination")
        destinationPopup.target = self
        destinationPopup.action = #selector(destinationChanged(_:))
        let saved = UserDefaults.standard.integer(forKey: Self.destinationDefaultsKey)
        destinationPopup.selectItem(at: saved == 1 ? 1 : 0)

        summaryLabel.font = .systemFont(ofSize: 11)
        summaryLabel.textColor = .secondaryLabelColor
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.maximumNumberOfLines = 2

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.lineBreakMode = .byWordWrapping
        errorLabel.maximumNumberOfLines = 2
        errorLabel.stringValue = ""

        let cancelButton = NSButton(title: "Cancel", target: self, action: #selector(cancelAction(_:)))
        cancelButton.keyEquivalent = "\u{1b}"
        cancelButton.bezelStyle = .rounded

        addButton.title = "Add to Arbor"
        addButton.keyEquivalent = "\r"
        addButton.bezelStyle = .rounded
        addButton.target = self
        addButton.action = #selector(addAction(_:))
        addButton.isEnabled = false

        let buttons = NSStackView(views: [cancelButton, addButton])
        buttons.orientation = .horizontal
        buttons.spacing = 8

        let stack = NSStackView(views: [
            heading, titleField, destinationPopup, summaryLabel, errorLabel, buttons,
        ])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 16, left: 16, bottom: 16, right: 16)
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)

        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stack.topAnchor.constraint(equalTo: view.topAnchor),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.bottomAnchor),
            titleField.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            destinationPopup.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            summaryLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            errorLabel.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -32),
            buttons.trailingAnchor.constraint(equalTo: stack.trailingAnchor, constant: -16),
        ])
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        guard reading == nil else { return }
        resolveSharedItem()
    }

    // MARK: reading

    private func resolveSharedItem() {
        guard
            let items = context?.inputItems.compactMap({ $0 as? NSExtensionItem }),
            !items.isEmpty
        else {
            showUnsupported()
            return
        }
        Task { @MainActor in
            let reading = await ShareItemReader.read(items)
            guard let reading else {
                self.showUnsupported()
                return
            }
            self.apply(reading)
        }
    }

    private func apply(_ reading: ShareItemReader.Reading) {
        self.reading = reading
        summaryLabel.stringValue = Self.summary(for: reading)
        if case .url = reading.payload.content, let suggested = reading.suggestedTitle {
            titleField.stringValue = suggested
        }
        addButton.isEnabled = true
        errorLabel.stringValue = ""
    }

    private func showUnsupported() {
        reading = nil
        summaryLabel.stringValue = "Arbor can capture selected text, a web link or an image."
        addButton.isEnabled = false
    }

    private static func summary(for reading: ShareItemReader.Reading) -> String {
        switch reading.payload.content {
        case .text(let text):
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false).count
            return lines > 1 ? "Text · \(lines) lines" : "Text · \(text.count) characters"
        case .url(let raw):
            let host = URL(string: raw)?.host ?? raw
            return "Link · \(host)"
        case .image(let pixelSize):
            guard pixelSize.count >= 2 else { return "Image" }
            return "Image · \(Int(pixelSize[0])) × \(Int(pixelSize[1])) px"
        }
    }

    // MARK: actions

    @objc private func destinationChanged(_ sender: Any?) {
        UserDefaults.standard.set(
            destinationPopup.indexOfSelectedItem, forKey: Self.destinationDefaultsKey)
    }

    @objc private func cancelAction(_ sender: Any?) {
        context?.cancelRequest(
            withError: NSError(
                domain: "com.arbor.share", code: NSUserCancelledError))
    }

    @objc private func addAction(_ sender: Any?) {
        guard let reading else { return }
        let title = titleField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var payload = reading.payload
        payload.destination = destinationPopup.indexOfSelectedItem == 1 ? .inbox : .newMap
        payload.title = title.isEmpty ? nil : title
        let stored = StoredShare(payload: payload, imageData: reading.imageData)

        do {
            let data = try ShareTransfer.encode(stored)
            let channel = NSPasteboard(name: NSPasteboard.Name(ShareTransfer.pasteboardName))
            channel.clearContents()
            guard
                channel.setData(
                    data, forType: NSPasteboard.PasteboardType(ShareTransfer.payloadType))
            else {
                throw TransferFailure()
            }
            guard let url = ArborURL.captureURL(id: stored.id), NSWorkspace.shared.open(url) else {
                channel.clearContents()
                throw TransferFailure()
            }
            context?.completeRequest(returningItems: [], completionHandler: nil)
        } catch ShareTransfer.TransferError.imageTooLarge {
            errorLabel.stringValue = "That image is too large to share. Try a smaller image."
        } catch {
            errorLabel.stringValue =
                "Arbor could not be opened. Make sure Arbor is installed, then try again."
        }
    }

    private struct TransferFailure: Error {}
}

extension ShareViewController {
    override func beginRequest(with context: NSExtensionContext) {
        requestContext = context
    }

    /// The live request context (the host sets both, depending on how the
    /// extension is hosted).
    private var context: NSExtensionContext? {
        requestContext ?? extensionContext
    }
}
