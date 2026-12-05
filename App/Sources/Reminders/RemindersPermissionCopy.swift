import AppKit
import Foundation

/// The permission and status copy shared by the sync sheet and
/// Settings ▸ Integrations, so the two surfaces never disagree
/// (F-TSK-4 "handle denied gracefully with a status row").
enum RemindersPermissionCopy {
    static func status(_ authorization: ReminderAuthorization) -> String {
        switch authorization {
        case .notDetermined: "Not requested"
        case .denied: "Denied"
        case .restricted: "Restricted by profile"
        case .fullAccess: "Full access"
        case .writeOnly: "Write-only access"
        }
    }

    static func guidance(_ authorization: ReminderAuthorization) -> String? {
        switch authorization {
        case .notDetermined:
            "Arbor asks for Reminders access only when you turn sync on."
        case .denied, .restricted:
            "Open System Settings ▸ Privacy & Security ▸ Reminders and allow Arbor, then try again."
        case .writeOnly:
            "Arbor needs full access to read changes back from Reminders. "
                + "Set Arbor to Full Access in System Settings ▸ Privacy & Security ▸ Reminders."
        case .fullAccess:
            nil
        }
    }

    static func symbol(_ authorization: ReminderAuthorization) -> String {
        switch authorization {
        case .notDetermined: "questionmark.circle"
        case .denied, .restricted, .writeOnly: "exclamationmark.triangle"
        case .fullAccess: "checkmark.circle"
        }
    }

    /// Opens the Reminders privacy pane.
    static func openSystemSettings() {
        guard
            let url = URL(
                string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders")
        else { return }
        NSWorkspace.shared.open(url)
    }
}
