import SwiftUI

/// Settings → Sync. Shown only when `AppModel.sync` exists (`SyncFeature.available`).
///
/// Copy follows SYNC.md's one unavoidable cost, said up front rather than buried: lose the
/// recovery code and every device, and the tin is gone — nobody, including us, can get it back.
struct SyncSettingsSection: View {
    let sync: SyncService

    @State private var shownCode: String?
    @State private var joining = false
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
                Button("Join With a Recovery Code…") { joining = true }
            }
        } header: {
            Text("Sync (preview)")
        } footer: {
            Text("Your tin is encrypted on this device before it leaves it. The server stores only data it cannot read, so if you lose your recovery code and all your devices, your synced tin cannot be recovered by anyone. Photos are not synced.")
        }
        .sheet(item: Binding(get: { shownCode.map(CodeBox.init) }, set: { shownCode = $0?.code })) { box in
            RecoveryCodeSheet(code: box.code) { shownCode = nil }
        }
        .sheet(isPresented: $joining) {
            JoinSyncSheet { code in
                guard sync.join(code: code) else { return false }
                Task { await sync.syncNow() }
                return true
            }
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
    @State private var pdf: SharePDF?
    @State private var making = false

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
                Button {
                    making = true
                    Task {
                        if let url = await RecoveryPageView.makePDF(code: code) { pdf = SharePDF(url: url) }
                        making = false
                    }
                } label: {
                    Label("Print or Save a Recovery Page", systemImage: "printer")
                }
                .disabled(making)
                Text("A page with this code as a QR to scan when restoring, and typed out. Anyone holding it can open your synced tin.")
                    .font(.footnote).foregroundStyle(.secondary)
                Spacer()
            }
            .padding()
            .navigationTitle("Recovery code")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", action: done) } }
            // The PDF holds the key: delete it as soon as the share sheet closes.
            .sheet(item: $pdf, onDismiss: { if let url = pdf?.url { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) } }) { item in
                ActivityShareSheet(items: [item.url])
            }
        }
    }
}

/// Join with a recovery code: typed, or scanned from the printed recovery page.
private struct JoinSyncSheet: View {
    /// Returns false when the code doesn't check out.
    let join: (String) -> Bool
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var failed = false
    @State private var scanning = false
    @State private var scanHint: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Recovery code", text: $text, axis: .vertical)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .font(.system(.body, design: .monospaced))
                    Button("Join") {
                        if join(text) { dismiss() } else { failed = true }
                    }
                    .disabled(text.isEmpty)
                } footer: {
                    Text(failed
                         ? "That code isn't right. Check it against the one you saved. Letters and numbers only; dashes and spaces don't matter."
                         : "Enter the code from your other device. What's on this device is merged in, not replaced.")
                }
                Section {
                    Button { scanHint = nil; scanning = true } label: {
                        Label("Scan Recovery Page", systemImage: "qrcode.viewfinder")
                    }
                } footer: {
                    Text("Point the camera at the QR code on a printed recovery page.")
                }
            }
            .navigationTitle("Join sync")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            .fullScreenCover(isPresented: $scanning) {
                ZStack(alignment: .bottom) {
                    QRScannerView { scanned in
                        switch RecoveryQR.read(scanned) {
                        case .root(let root):
                            let code = RecoveryCode.encode(root: root)
                            guard join(code) else { scanHint = Self.damaged; return false }
                            scanning = false
                            dismiss()
                            return true
                        case .damaged: scanHint = Self.damaged
                        case .cardLabel: scanHint = "That's a card label, not a recovery page."
                        case .notRecovery: scanHint = "That code isn't a recovery page from The Tin."
                        }
                        return false
                    }
                    .ignoresSafeArea()
                    VStack(spacing: 12) {
                        Text(scanHint ?? "Point at the QR code on your recovery page.")
                            .multilineTextAlignment(.center)
                            .padding(12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                        Button("Cancel") { scanning = false }
                            .buttonStyle(.borderedProminent)
                    }
                    .padding(.bottom, 40)
                    .padding(.horizontal)
                }
            }
        }
    }

    private static let damaged = "That recovery code didn't read cleanly. Try again in better light, or type the code printed under it."
}
