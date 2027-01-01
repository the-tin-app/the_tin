import SwiftUI

/// Everything about one card in the scan tray that doesn't need a place on its row: for now, which
/// card it is. Works on its own copy of the draft, so Cancel leaves the tray as it was.
struct TrayCardEditor: View {
    let store: CatalogStore
    var wants: WantsModel? = nil
    let onSave: (ScanDraft) -> Void

    private let original: ScanDraft
    @State private var draft: ScanDraft
    /// Read when the card changes, never in `body`: typing would read the catalog on every letter.
    @State private var card: CardRecord?
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss

    init(draft: ScanDraft, store: CatalogStore, wants: WantsModel? = nil,
         onSave: @escaping (ScanDraft) -> Void) {
        self.store = store
        self.wants = wants
        self.onSave = onSave
        original = draft
        _draft = State(initialValue: draft)
    }

    var body: some View {
        Form {
            cardSection
        }
        .navigationTitle("Edit scan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { onSave(draft); dismiss() }
            }
        }
        .interactiveDismissDisabled(draft != original)
        .task(id: draft.cardId) { card = try? store.card(id: draft.cardId) }
        .sheet(isPresented: $choosing) {
            NavigationStack {
                TradeCatalogPicker(store: store, wants: wants, title: "Which card is it?",
                                   startingText: card?.name ?? "") { picked in
                    draft.changeCard(to: picked, in: store)
                    choosing = false
                }
            }
        }
    }

    private var cardSection: some View {
        Section {
            HStack(alignment: .top, spacing: 14) {
                CardImageView(card: card, quality: "low").frame(width: 84)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(card?.name ?? draft.cardId).font(.headline)
                    if let card {
                        Text(store.setAndNumber(card)).font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .accessibilityElement(children: .combine)
            }
            Button("Wrong card? Pick another", systemImage: "magnifyingglass") { choosing = true }
        } footer: {
            Text("What you've set on this scan stays when you change the card.")
        }
    }
}
