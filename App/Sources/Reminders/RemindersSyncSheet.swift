import AppKit
import Foundation
import MapCore

/// Format ▸ Sync Tasks with Reminders… (F-TSK-4): the per-document opt-in
/// sheet. It chooses the Reminders list (an existing one or a new list
/// named after the map) and the Inbox node for reminders created in that
/// list.
@MainActor
final class RemindersSyncSheetController: NSViewController {
    unowned let coordinator: RemindersSyncCoordinator
    private var lists: [ReminderListRef] = []
    private var nodeChoices: [(id: String, title: String)] = []

    private let listPopup = NSPopUpButton()
    private let inboxPopup = NSPopUpButton()
    private let syncCheckbox = NSButton(
        checkboxWithTitle: "Sync this document with Reminders", target: nil, action: nil)
    private let deleteCheckbox = NSButton(
        checkboxWithTitle: "Delete the reminder when its task is deleted", target: nil, action: nil)
    private let permissionLabel = NSTextField(labelWithString: "")
    private let openSettingsButton = NSButton(
        title: "Open System Settings…", target: nil, action: #selector(openSettingsTapped))
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    /// ADR-0048: warns when the chosen list is already synced by another
    /// open map (two maps writing one list can overwrite each other's
    /// reminders).
    private let sharedListWarning = NSTextField(wrappingLabelWithString: "")
    private let primaryButton = NSButton(title: "Start Syncing", target: nil, action: nil)
    private let secondaryButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let spinner = NSProgressIndicator()
    private var previousStatusHandler: ((RemindersSyncStatus) -> Void)?
    private var isBusy = false

    init(coordinator: RemindersSyncCoordinator) {
        self.coordinator = coordinator
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        nil
    }

    func present(over window: NSWindow) {
        view.frame = NSRect(x: 0, y: 0, width: 480, height: 440)
        let state = coordinator.state
        syncCheckbox.state = state.enabled ? .on : .off
        deleteCheckbox.state = state.deleteRemindersWithTasks ? .on : .off
        collectNodeChoices()
        buildUI()
        previousStatusHandler = coordinator.onStatusChange
        coordinator.onStatusChange = { [weak self] status in
            self?.previousStatusHandler?(status)
            self?.render(status)
        }
        render(coordinator.status)
        if state.enabled {
            Task { await loadLists() }
        } else if coordinator.authorization().canSync {
            Task { await loadLists() }
        }
        window.beginSheet(view.window!) { [weak self] _ in
            guard let self else { return }
            self.coordinator.onStatusChange = self.previousStatusHandler
        }
        view.window?.makeFirstResponder(syncCheckbox)
    }

    // MARK: UI

    private func buildUI() {
        let title = NSTextField(labelWithString: "Sync Tasks with Reminders")
        title.font = .boldSystemFont(ofSize: 15)

        let intro = NSTextField(
            wrappingLabelWithString:
                "Tasks in this document become reminders in one Reminders list, and edits in "
                + "either place sync both ways. Reminders you add to that list appear under the "
                + "Inbox node. Nothing syncs until you start it, and Arbor never contacts the network."
        )
        intro.font = .systemFont(ofSize: 11)
        intro.textColor = .secondaryLabelColor

        permissionLabel.font = .systemFont(ofSize: 11)
        permissionLabel.textColor = .secondaryLabelColor
        openSettingsButton.bezelStyle = .rounded
        openSettingsButton.controlSize = .small
        openSettingsButton.target = self

        syncCheckbox.target = self
        syncCheckbox.action = #selector(syncToggled)
        syncCheckbox.toolTip = "Turn two-way Reminders sync on for this document."
        deleteCheckbox.target = self
        deleteCheckbox.action = #selector(selectionChanged)
        deleteCheckbox.toolTip = "Off by default: deleting a task only removes its link."
        deleteCheckbox.setAccessibilityLabel("Delete reminder when its task is deleted")

        listPopup.target = self
        listPopup.action = #selector(selectionChanged)
        listPopup.setAccessibilityLabel("Reminders list")
        inboxPopup.target = self
        inboxPopup.action = #selector(selectionChanged)
        inboxPopup.setAccessibilityLabel("Inbox node for new reminders")

        let listLabel = NSTextField(labelWithString: "Reminders list")
        let inboxLabel = NSTextField(labelWithString: "New reminders go under")
        listLabel.font = .systemFont(ofSize: 11)
        inboxLabel.font = .systemFont(ofSize: 11)
        listLabel.textColor = .secondaryLabelColor
        inboxLabel.textColor = .secondaryLabelColor

        statusLabel.font = .systemFont(ofSize: 11)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        sharedListWarning.font = .systemFont(ofSize: 11)
        sharedListWarning.textColor = .systemOrange
        sharedListWarning.isHidden = true
        sharedListWarning.setAccessibilityLabel("Reminders list already in use")

        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        primaryButton.bezelStyle = .rounded
        primaryButton.keyEquivalent = "\r"
        primaryButton.target = self
        primaryButton.action = #selector(primaryTapped)
        secondaryButton.bezelStyle = .rounded
        secondaryButton.keyEquivalent = "\u{1b}"
        secondaryButton.target = self
        secondaryButton.action = #selector(secondaryTapped)

        let height = view.frame.height
        title.frame = NSRect(x: 20, y: height - 34, width: 340, height: 20)
        intro.frame = NSRect(x: 20, y: height - 100, width: 440, height: 58)
        permissionLabel.frame = NSRect(x: 20, y: height - 128, width: 300, height: 16)
        openSettingsButton.frame = NSRect(x: 330, y: height - 134, width: 130, height: 24)
        syncCheckbox.frame = NSRect(x: 20, y: height - 166, width: 350, height: 20)
        listLabel.frame = NSRect(x: 20, y: height - 194, width: 160, height: 16)
        listPopup.frame = NSRect(x: 20, y: height - 222, width: 440, height: 26)
        sharedListWarning.frame = NSRect(x: 20, y: height - 262, width: 440, height: 30)
        inboxLabel.frame = NSRect(x: 20, y: height - 292, width: 220, height: 16)
        inboxPopup.frame = NSRect(x: 20, y: height - 320, width: 440, height: 26)
        deleteCheckbox.frame = NSRect(x: 20, y: height - 352, width: 400, height: 20)
        spinner.frame = NSRect(x: 20, y: 18, width: 16, height: 16)
        statusLabel.frame = NSRect(x: 42, y: 16, width: 250, height: 30)
        primaryButton.frame = NSRect(x: 350, y: 12, width: 110, height: 28)
        secondaryButton.frame = NSRect(x: 240, y: 12, width: 104, height: 28)

        for subview in [
            title, intro, permissionLabel, openSettingsButton, syncCheckbox, listLabel, listPopup,
            sharedListWarning, inboxLabel, inboxPopup, deleteCheckbox, spinner, statusLabel,
            primaryButton, secondaryButton,
        ] {
            view.addSubview(subview)
        }
        updateControls()
    }

    private func collectNodeChoices() {
        let model = coordinator.documentModel
        var visited: Set<String> = []
        func walk(_ id: String, depth: Int) {
            guard let node = model.nodes[id], !visited.contains(id) else { return }
            visited.insert(id)
            let prefix = depth == 0 ? "" : String(repeating: "— ", count: min(depth, 4))
            nodeChoices.append((id, prefix + node.title.text))
            for child in node.children { walk(child, depth: depth + 1) }
        }
        for root in model.roots { walk(root, depth: 0) }
        let rest = model.nodes.keys.filter { !visited.contains($0) }.sorted()
        for id in rest {
            nodeChoices.append((id, model.nodes[id]?.title.text ?? "Untitled"))
        }
    }

    private func reloadListPopup() {
        listPopup.removeAllItems()
        listPopup.addItem(withTitle: "New list — “\(coordinator.documentName)”")
        let storedList = coordinator.state.listIdentifier
        if !lists.isEmpty {
            listPopup.menu?.addItem(.separator())
            for list in lists {
                let item = NSMenuItem(title: list.title, action: nil, keyEquivalent: "")
                item.representedObject = list.identifier
                listPopup.menu?.addItem(item)
                if list.identifier == storedList { listPopup.select(item) }
            }
        }
        if storedList == nil { listPopup.selectItem(at: 0) }
        reloadInboxPopup()
    }

    private func reloadInboxPopup() {
        inboxPopup.removeAllItems()
        inboxPopup.addItem(withTitle: "New “Inbox” node")
        inboxPopup.menu?.addItem(.separator())
        let stored = coordinator.state.inboxNodeID
        for choice in nodeChoices {
            let item = NSMenuItem(title: choice.title, action: nil, keyEquivalent: "")
            item.representedObject = choice.id
            inboxPopup.menu?.addItem(item)
            if choice.id == stored { inboxPopup.select(item) }
        }
        if stored == nil {
            // Reuse an existing "Inbox" node instead of minting a second
            // one; otherwise default to creating it.
            let existing = nodeChoices.first { choice in
                choice.title.compare("Inbox", options: .caseInsensitive) == .orderedSame
            }
            let match = existing.flatMap { choice in
                inboxPopup.itemArray.first { ($0.representedObject as? String) == choice.id }
            }
            if let match {
                inboxPopup.select(match)
            } else {
                inboxPopup.selectItem(at: 0)
            }
        }
        updateControls()
    }

    private func loadLists() async {
        guard coordinator.authorization().canSync else {
            updateControls()
            return
        }
        do {
            lists = try await coordinator.availableLists()
        } catch {
            lists = []
        }
        reloadListPopup()
    }
}

// MARK: selection, status and actions (kept in an extension so the
// controller's main body stays within the lint budget)

@MainActor
extension RemindersSyncSheetController {
    private var selectedInboxID: String? {
        inboxPopup.selectedItem?.representedObject as? String
    }

    private var selectedList: ReminderListChoice {
        guard let identifier = listPopup.selectedItem?.representedObject as? String,
            let list = lists.first(where: { $0.identifier == identifier })
        else { return .new }
        return .existing(list)
    }

    private var selectionMatchesStored: Bool {
        let state = coordinator.state
        let listMatches: Bool
        switch selectedList {
        case .existing(let list): listMatches = state.listIdentifier == list.identifier
        case .new: listMatches = state.listIdentifier == nil
        }
        let inboxMatches = selectedInboxID == state.inboxNodeID
        return listMatches && inboxMatches && state.enabled
            && deleteCheckbox.state == (state.deleteRemindersWithTasks ? .on : .off)
    }

    private func updateControls() {
        let enabled = syncCheckbox.state == .on
        listPopup.isEnabled = enabled
        inboxPopup.isEnabled = enabled
        deleteCheckbox.isEnabled = enabled
        updateSharedListWarning(enabled: enabled)
        let authorization = coordinator.authorization()
        permissionLabel.stringValue = "Reminders access: \(RemindersPermissionCopy.status(authorization))"
        permissionLabel.textColor = authorization.canSync ? .secondaryLabelColor : .systemOrange
        openSettingsButton.isHidden =
            authorization != .denied && authorization != .restricted
            && authorization != .writeOnly
        openSettingsButton.setAccessibilityLabel("Open Reminders privacy settings")
        if !enabled {
            primaryButton.title = "Start Syncing"
        } else if selectionMatchesStored {
            primaryButton.title = "Sync Now"
        } else {
            primaryButton.title = coordinator.state.enabled ? "Apply & Sync" : "Start Syncing"
        }
        secondaryButton.title = coordinator.state.enabled ? "Stop Syncing" : "Cancel"
        primaryButton.isEnabled = !isBusy
        secondaryButton.isEnabled = !isBusy
        syncCheckbox.isEnabled = !isBusy
        if !enabled {
            statusLabel.stringValue = RemindersPermissionCopy.guidance(authorization) ?? ""
        }
    }

    /// ADR-0048: a chosen list that another open map already syncs is a
    /// data hazard (both maps would write the same reminders), so the
    /// sheet says so before the user starts.
    private func updateSharedListWarning(enabled: Bool) {
        guard enabled, let identifier = listPopup.selectedItem?.representedObject as? String,
            let list = lists.first(where: { $0.identifier == identifier })
        else {
            sharedListWarning.isHidden = true
            sharedListWarning.stringValue = ""
            return
        }
        let others = coordinator.otherSyncingDocuments(usingList: list.identifier)
        guard !others.isEmpty else {
            sharedListWarning.isHidden = true
            sharedListWarning.stringValue = ""
            return
        }
        let names = others.joined(separator: ", ")
        sharedListWarning.stringValue =
            "“\(list.title)” is already synced by \(names). Two maps writing one list can "
            + "overwrite each other's reminders."
        sharedListWarning.isHidden = false
        sharedListWarning.setAccessibilityValue(sharedListWarning.stringValue)
    }

    private func render(_ status: RemindersSyncStatus) {
        switch status {
        case .synced(_, let summary):
            statusLabel.stringValue = summary.text
        case .failed(let message):
            statusLabel.stringValue = message
            statusLabel.textColor = .systemRed
        case .off:
            statusLabel.stringValue = RemindersPermissionCopy.guidance(coordinator.authorization()) ?? ""
        default:
            statusLabel.stringValue = coordinator.statusText
        }
        if case .failed = status {} else { statusLabel.textColor = .secondaryLabelColor }
        updateControls()
    }

    private func setBusy(_ busy: Bool) {
        isBusy = busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        updateControls()
    }

    // MARK: actions

    @objc private func syncToggled(_ sender: Any?) {
        guard syncCheckbox.state == .on else {
            updateControls()
            return
        }
        Task {
            let authorization = coordinator.authorization()
            if authorization.canSync {
                await loadLists()
                updateControls()
                return
            }
            guard await coordinator.requestFullAccess() else {
                syncCheckbox.state = .off
                render(coordinator.status)
                return
            }
            await loadLists()
            updateControls()
        }
    }

    @objc private func selectionChanged(_ sender: Any?) {
        updateControls()
    }

    @objc private func primaryTapped(_ sender: Any?) {
        guard syncCheckbox.state == .on else {
            // Nothing to sync: the checkbox is the opt-in.
            NSSound.beep()
            return
        }
        if coordinator.state.enabled && selectionMatchesStored {
            coordinator.syncNow()
            close(.OK)
            return
        }
        setBusy(true)
        Task {
            // The Inbox node is created by `enable` itself, after the
            // permission and list steps succeeded — a failed opt-in must
            // leave the map untouched (ADR-0048).
            let choice = selectedList
            let deleteReminders = deleteCheckbox.state == .on
            let listTitle = coordinator.documentName
            let ok = await coordinator.enable(
                listChoice: choice,
                inboxNodeID: selectedInboxID,
                deleteRemindersWithTasks: deleteReminders,
                listTitle: listTitle)
            setBusy(false)
            if ok {
                close(.OK)
            } else {
                render(coordinator.status)
            }
        }
    }

    @objc private func secondaryTapped(_ sender: Any?) {
        if coordinator.state.enabled {
            coordinator.disable()
        }
        close(.cancel)
    }

    @objc private func openSettingsTapped(_ sender: Any?) {
        RemindersPermissionCopy.openSystemSettings()
    }

    private func close(_ code: NSApplication.ModalResponse) {
        view.window?.sheetParent?.endSheet(view.window!, returnCode: code)
    }
}
