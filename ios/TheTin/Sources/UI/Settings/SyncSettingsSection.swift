import SwiftUI

/// Settings → Sync (preview). Shown only when `AppModel.sync` exists, i.e. debug builds with the
/// `syncPreview` default set, until the `tin-sync` bucket is live.
///
/// Copy follows SYNC.md's one unavoidable cost, said up front rather than buried: lose the
/// recovery code and every device, and the tin is gone — nobody, including us, can get it back.
struct SyncSettingsSection: View {
    let sync: SyncService

    @State private var shownCode: String?
    @State private var joining = false
    @State private var joinText = ""
    @State private var joinFailed = false
    @State private var confirmDelete = false
    @State private var error: String?

    var body: some View {
        Section {
            if sync.isOn {
                LabeledContent("Sync", value: statusText)
                Button("Sync Now") { Task { await sync.syncNow() } }
                    .disabled(sync.status == .syncing)
                Button("Show Recovery Code") { shownCode = sync.recoveryCode() }
                Button("Turn Off on This Device") {
                    Task { try? await sync.turnOff(deleteCloudData: false) }
                }
                Button("Delete Synced Data…", role: .destructive) { confirmDelete = true }
            } else {
                Button("Turn On Sync") { shownCode = sync.enable() }
                Button("Join With a Recovery Code…") { joinText = ""; joining = true }
            }
        } header: {
            Text("Sync (preview)")
        } footer: {
            Text("Your tin is encrypted on this device before it leaves it. The server stores only data it cannot read, so if you lose your recovery code and all your devices, your synced tin cannot be recovered by anyone. Photos are not synced.")
        }
        .sheet(item: Binding(get: { shownCode.map(CodeBox.init) }, set: { shownCode = $0?.code })) { box in
            RecoveryCodeSheet(code: box.code) { shownCode = nil }
        }
        .alert("Join sync", isPresented: $joining) {
            TextField("Recovery code", text: $joinText)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
            Button("Join") {
                if sync.join(code: joinText) { Task { await sync.syncNow() } } else { joinFailed = true }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Enter the code from your other device. What's on this device is merged in, not replaced.")
        }
        .alert("That code isn't right", isPresented: $joinFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Check it against the one you saved. Letters and numbers only; dashes and spaces don't matter.")
        }
        .confirmationDialog("Delete synced data?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete From the Server", role: .destructive) {
                Task {
                    do { try await sync.turnOff(deleteCloudData: true) }
                    catch { self.error = SyncService.describe(error) }
                }
            }
        } message: {
            Text("This removes your synced tin from the server and stops sync on every device using this recovery code. The tin on this device stays.")
        }
        .alert("Couldn't delete", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(error ?? "")
        }
    }

    private var statusText: String {
        switch sync.status {
        case .off: return "Off"
        case .syncing: return "Syncing…"
        case .idle(nil): return "On"
        case .idle(let at?): return "Synced \(at.formatted(date: .omitted, time: .shortened))"
        case .failed(let why): return why
        }
    }

    private struct CodeBox: Identifiable { let code: String; var id: String { code } }
}

private struct RecoveryCodeSheet: View {
    let code: String
    let done: () -> Void

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 20) {
                Text("Write this down and keep it somewhere safe. It is the only way to add a non-Apple device, or to get your synced tin back if you lose this one.")
                Text(code)
                    .font(.system(.title3, design: .monospaced).weight(.semibold))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
                Text("Nobody else has a copy, including us.")
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .navigationTitle("Recovery code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) } }
        }
    }
}
