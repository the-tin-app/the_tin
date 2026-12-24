import SwiftUI

/// The year in cards, plus every card that has a story.
struct YearRecapView: View {
    let model: CollectionModel
    let store: CatalogStore
    @State private var year = Calendar.current.component(.year, from: Date())

    var body: some View {
        let r = YearRecap.compute(model.allEntries, year: year)
        List {
            Section {
                Picker("Year", selection: $year) {
                    ForEach(years, id: \.self) { Text(String($0)).tag($0) }
                }
                LabeledContent("Cards added", value: "\(r.added)")
                LabeledContent("Pulled from packs", value: "\(r.pulled)")
                LabeledContent("Came back graded", value: "\(r.graded.count)")
                LabeledContent("Left the tin", value: "\(r.gone)")
            }
            if let id = r.bestGrade, let e = entry(id) {
                Section("Best grade this year") { link(e) }
            }
            if let id = r.longestKept, let e = entry(id) {
                Section("Kept the longest") { link(e) }
            }
            Section("Cards with a story") {
                if r.withStories.isEmpty {
                    Text("Write a card's story from its edit screen — where it came from, why it matters.")
                        .foregroundStyle(.secondary)
                }
                ForEach(r.withStories.compactMap(entry)) { e in
                    NavigationLink { CopyHistoryView(entryId: e.id, cardName: name(e)) } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(name(e))
                            Text(e.note ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    }
                }
            }
        }
        .navigationTitle("Card stories")
    }

    private var years: [Int] {
        let cal = Calendar.current
        let first = model.allEntries.map { cal.component(.year, from: $0.acquiredAt ?? $0.addedAt) }.min()
            ?? cal.component(.year, from: Date())
        return Array(first...cal.component(.year, from: Date())).reversed()
    }

    private func entry(_ id: String) -> CollectionEntry? { model.allEntries.first { $0.id == id } }
    private func name(_ e: CollectionEntry) -> String { (try? store.card(id: e.cardId))?.name ?? e.cardId }

    private func link(_ e: CollectionEntry) -> some View {
        NavigationLink { CopyHistoryView(entryId: e.id, cardName: name(e)) } label: {
            HStack {
                Text(name(e))
                Spacer()
                Text([e.graderValue?.label, e.gradeLabel ?? e.gradeValue.map { String($0.rawValue.dropFirst(3)) },
                      e.acquiredAt.map { "since \($0.formatted(.dateTime.year()))" }]
                    .compactMap { $0 }.joined(separator: " "))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
