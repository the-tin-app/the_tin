import SwiftUI

/// The small scanner on trial, on screen. Testers only: see `SmallScannerModel`.

/// In the viewfinder: which scanner is looking and how long the last card took. Tap to switch.
struct ScannerTrialChip: View {
    let small: SmallScannerModel
    let reading: ScanReading?

    private var text: String {
        guard let reading, reading.scanner == small.choice else { return "\(small.choice.label) scanner" }
        return reading.summary
    }

    var body: some View {
        Menu {
            ForEach(ScannerKind.allCases) { kind in
                Button { small.choose(kind) } label: {
                    if kind == small.choice { Label("\(kind.label) scanner", systemImage: "checkmark") }
                    else { Text("\(kind.label) scanner") }
                }
            }
        } label: {
            Text(text)
                .font(.footnote.weight(.medium).monospacedDigit()).foregroundStyle(.primary)
                .padding(.horizontal, 12).padding(.vertical, 7)
                .background(.ultraThinMaterial, in: Capsule())
        }
        .accessibilityLabel("Scanner on trial, \(text)")
        .accessibilityHint("Switches between the two scanners")
    }
}

/// In Settings → Testing.
struct ScannerTrialRows: View {
    let small: SmallScannerModel
    @State private var confirmingDelete = false

    var body: some View {
        Picker("Card scanner", selection: Binding(get: { small.choice }, set: { small.choose($0) })) {
            ForEach(ScannerKind.allCases) { Text($0.label).tag($0) }
        }
        if small.choice == .small {
            LabeledContent("Small scanner", value: status)
            if case .failed(let message) = small.phase {
                Text(message).font(.caption).foregroundStyle(.secondary)
                Button("Try again") { small.retry() }
            }
            if let check = small.check {
                LabeledContent("Same as in training", value: check.matches ? "Yes" : "No")
                Text(check.detail).font(.caption).foregroundStyle(.secondary)
            }
        }
        ForEach(ScannerKind.allCases) { kind in
            LabeledContent("Time, \(kind == .standard ? "today's" : "small")", value: small.timeSummary(kind))
        }
        if small.installedVersion != nil {
            Button("Delete small scanner", role: .destructive) { confirmingDelete = true }
                .confirmationDialog("Delete the small scanner?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                    Button("Delete", role: .destructive) { small.delete() }
                    Button("Cancel", role: .cancel) {}
                } message: {
                    Text("Scanning goes back to today's scanner. You can download the small one again.")
                }
        }
    }

    private var status: String {
        switch small.phase {
        case .off: return "Off"
        case .downloading(let p): return p.byteSummary
        case .preparing: return "Getting ready…"
        case .failed: return "Not ready"
        case .ready:
            let size = small.downloadBytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
            return [small.installedVersion.map { "v\($0)" }, size].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

/// The Scan tab while the small scanner is on its way.
struct SmallScannerWaitingView: View {
    let small: SmallScannerModel
    let message: String?

    var body: some View {
        VStack(spacing: 14) {
            if let message {
                ContentUnavailableView("Small scanner not ready", systemImage: "camera.metering.unknown",
                                       description: Text(message))
                Button("Try again") { small.retry() }.buttonStyle(.borderedProminent)
            } else if case .downloading(let p) = small.phase {
                ProgressView(value: p.fraction).frame(maxWidth: 260)
                Text(p.byteSummary).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                Text("Downloading the small scanner.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                TinLoadingView(label: "Getting the small scanner ready…")
            }
            Button("Use today's scanner") { small.choose(.standard) }.buttonStyle(.bordered)
        }
        .padding(28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
