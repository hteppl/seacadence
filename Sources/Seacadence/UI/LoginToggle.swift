import ServiceManagement
import SwiftUI

struct LoginToggle: View {
    @State private var status = SMAppService.mainApp.status
    @State private var failed = false

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            if status == .requiresApproval {
                Button("Review Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    .buttonStyle(.textLink)
            } else {
                Toggle("Launch at login", isOn: Binding(get: { status == .enabled }, set: { update($0) }))
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            if failed { Text("Check Login Items").font(.caption).foregroundColor(Theme.care) }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            status = SMAppService.mainApp.status
        }
    }

    private func update(_ enabled: Bool) {
        do {
            if enabled { try SMAppService.mainApp.register() }
            else { try SMAppService.mainApp.unregister() }
            failed = false
        } catch { failed = true }
        status = SMAppService.mainApp.status
    }
}
