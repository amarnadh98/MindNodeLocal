import AppKit
import Foundation
import SwiftUI

/// Settings ▸ Integrations ▸ Apple Reminders (F-TSK-4). Reminders sync
/// is per document, so this row reports the system-wide permission and
/// how many open documents opted in, and opens the front document's
/// sync sheet. Permission is requested only when the user asks here or
/// opts a document in.
@MainActor
final class RemindersIntegrationModel: ObservableObject {
    @Published private(set) var authorization: ReminderAuthorization
    @Published private(set) var syncingDocumentCount = 0

    private let permissionProvider: () -> ReminderAuthorization
    private let requester: () async -> Bool

    init(
        permissionProvider: @escaping () -> ReminderAuthorization = {
            EventKitReminderStore.currentAuthorization()
        },
        requester: @escaping () async -> Bool = {
            await EventKitReminderStore().requestFullAccess()
        }
    ) {
        self.permissionProvider = permissionProvider
        self.requester = requester
        authorization = permissionProvider()
        refresh()
    }

    var statusText: String {
        RemindersPermissionCopy.status(authorization)
    }

    var guidanceText: String {
        RemindersPermissionCopy.guidance(authorization)
            ?? "Arbor has full access to Reminders. Each document opts in from its own window."
    }

    var symbolName: String {
        RemindersPermissionCopy.symbol(authorization)
    }

    var canRequestAccess: Bool {
        authorization == .notDetermined
    }

    var showsOpenSystemSettings: Bool {
        authorization == .denied || authorization == .restricted || authorization == .writeOnly
    }

    var syncingSummary: String {
        switch syncingDocumentCount {
        case 0: "No open document is syncing"
        case 1: "1 open document is syncing"
        default: "\(syncingDocumentCount) open documents are syncing"
        }
    }

    /// Re-reads permission and the open documents' opt-in state. Called
    /// when the tab appears and after a request.
    func refresh() {
        authorization = permissionProvider()
        syncingDocumentCount =
            NSDocumentController.shared.documents
            .compactMap { $0 as? MapDocument }
            .filter { $0.remindersSyncState?.enabled == true }
            .count
    }

    func requestAccess() {
        Task {
            _ = await requester()
            refresh()
        }
    }

    func openSystemSettings() {
        RemindersPermissionCopy.openSystemSettings()
    }

    /// Opens the sync sheet of the frontmost open map (the per-document
    /// opt-in lives there, not in Settings).
    func manageFrontDocument() {
        let documents = NSDocumentController.shared.documents.compactMap { $0 as? MapDocument }
        let visible = documents.first { document in
            document.windowControllers.contains { $0.window?.isVisible == true }
        }
        guard
            let document = visible ?? documents.first,
            let controller = document.windowControllers.compactMap({ $0 as? DocumentWindowController })
                .first,
            let window = controller.window
        else {
            let alert = NSAlert()
            alert.messageText = "Open a map first"
            alert.informativeText =
                "Reminders sync is configured per document. Open a map, then choose "
                + "Format ▸ Sync Tasks with Reminders…."
            alert.runModal()
            return
        }
        window.makeKeyAndOrderFront(nil)
        document.remindersSync.presentSheet(over: window)
    }
}

/// The SwiftUI rows hosted in Settings ▸ Integrations.
struct RemindersIntegrationView: View {
    @ObservedObject var model: RemindersIntegrationModel

    var body: some View {
        Section("Apple Reminders") {
            LabeledContent("Access") {
                HStack(spacing: 6) {
                    Image(systemName: model.symbolName)
                        .foregroundStyle(model.authorization.canSync ? .green : .orange)
                    Text(model.statusText)
                        .foregroundStyle(.secondary)
                }
            }
            Text(model.guidanceText)
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                if model.canRequestAccess {
                    Button("Allow Access…") { model.requestAccess() }
                }
                if model.showsOpenSystemSettings {
                    Button("Open System Settings…") { model.openSystemSettings() }
                }
                Button("Manage in Document…") { model.manageFrontDocument() }
            }
            Text(model.syncingSummary)
                .font(.callout)
                .foregroundStyle(.secondary)
            Text(
                "Syncing is per document and opt-in: in a map window choose "
                    + "Format ▸ Sync Tasks with Reminders… to pick the Reminders list and Inbox node."
            )
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }
}
