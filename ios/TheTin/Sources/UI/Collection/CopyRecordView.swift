import SwiftUI

/// A published copy record, read the way a stranger reads it. Two uses:
///
/// - **Preview**, before the owner publishes: built from their own card on the phone, so they
///   see exactly what the label will show (and what it won't) before anything leaves it.
/// - **Someone else's label**, scanned in the app: fetched from `/copy/<id>` and opened with
///   the key in the label (`AppModel.openLabel`).
///
/// Wording lives in `CopyRecordText`, shared with the web page.
struct CopyRecordView: View {
    let record: CopyRecord

    var body: some View {
        let rows = CopyRecordText.rows(record)
        let history = CopyRecordText.history(record)
        List {
            Section {
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.n ?? record.c).font(.headline)
                    if let s = record.s { Text(s).font(.subheadline).foregroundStyle(.secondary) }
                }
                ForEach(rows, id: \.label) { row in
                    LabeledContent(row.label, value: row.value)
                }
            } header: {
                Text(CopyRecordText.heading)
            } footer: {
                if let hint = CopyRecordText.certHint(record) { Text(hint) }
            }
            if !history.isEmpty {
                Section {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, line in
                        if let gap = line.gap {
                            Text(gap).font(.caption).foregroundStyle(.secondary).listRowSeparator(.hidden)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(line.text)
                            HStack(spacing: 6) {
                                Text(Self.display(line.day))
                                if let d = line.detail { Text("·"); Text(d) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text(CopyRecordText.historyHeading)
                }
            }
            Section {
                Text(CopyRecordText.footnote(record)).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private static func display(_ day: String) -> String {
        // The record's days are UTC calendar days; show that day, not the reader's shifted one.
        var style = Date.FormatStyle(date: .abbreviated, time: .omitted)
        style.timeZone = TimeZone(identifier: "UTC")!
        return CopyRecordText.parseDay(day)?.formatted(style) ?? day
    }
}

/// The owner's last look before publishing: the record as it will read, what is never in it,
/// and one button. Turning the switch on lands here rather than publishing at once.
struct PublishPreviewSheet: View {
    let record: CopyRecord
    let alreadyPublished: Bool
    let onPublish: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var working = false

    var body: some View {
        NavigationStack {
            CopyRecordView(record: record)
                .safeAreaInset(edge: .bottom) {
                    VStack(spacing: 8) {
                        Text("Never shown: where it's kept, what you paid, who it came from, details you wrote, your notes or photos.")
                            .font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                        if !alreadyPublished {
                            Button {
                                working = true
                                Task { await onPublish(); working = false; dismiss() }
                            } label: {
                                HStack { Text("Publish"); if working { ProgressView() } }
                                    .frame(maxWidth: .infinity)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(working)
                        }
                    }
                    .padding()
                    .background(.bar)
                }
                .navigationTitle(alreadyPublished ? "Public record" : "Before you publish")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(alreadyPublished ? "Done" : "Cancel") { dismiss() }
                    }
                }
        }
    }
}

/// Someone else's card, from its label: their published record, on top of the card page.
struct OwnerRecordSheet: View {
    let record: CopyRecord
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            CopyRecordView(record: record)
                .navigationTitle(record.i)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}
