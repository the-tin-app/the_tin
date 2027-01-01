import SwiftUI

/// Everything about one card in the scan tray that doesn't need a place on its row: which card it is,
/// how many there are, and the slab it is in. Works on its own copy of the draft, so Cancel leaves
/// the tray as it was.
struct TrayCardEditor: View {
    let store: CatalogStore
    var wants: WantsModel? = nil
    let onSave: (ScanDraft) -> Void

    private let original: ScanDraft
    @State private var draft: ScanDraft
    /// Read when the card changes, never in `body`: typing would read the catalog on every letter.
    @State private var card: CardRecord?
    /// For the line that says which price values a slab.
    @State private var price: PriceRecord?
    @State private var choosing = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.hidesPrices) private var hidesPrices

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
            copySection
            if draft.gradeValue != nil { slabSection }
        }
        .navigationTitle("Edit scan")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { onSave(draft); dismiss() }
            }
        }
        .interactiveDismissDisabled(draft.settled != original)
        .task(id: draft.cardId) {
            card = try? store.card(id: draft.cardId)
            price = try? store.price(cardId: draft.cardId)
        }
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

    private var copySection: some View {
        Section {
            if draft.isOneCard {
                LabeledContent("Count", value: "1")
            } else {
                Stepper("Count: \(draft.qty)", value: $draft.qty, in: 1...999)
            }
            // The same choices as the card form: a slab's grade is its condition.
            Picker("Grade", selection: $draft.gradeValue) {
                Text("Raw").tag(Grade?.none)
                ForEach(Grade.allCases) { Text($0.label).tag(Grade?.some($0)) }
            }
            if draft.gradeValue == nil {
                Picker("Condition", selection: $draft.condition) {
                    ForEach(CardCondition.allCases) { Text($0.rawValue).tag($0) }
                }
            }
        } footer: {
            if draft.gradeValue != nil {
                Text("A graded card counts as one.")
            } else if draft.isOneCard {
                Text("You measured this card's centering, so it counts as one.")
            }
        }
    }

    private var slabSection: some View {
        Section {
            Picker("Graded by", selection: $draft.graderValue) {
                ForEach(GradingCompany.allCases) { Text($0.label).tag($0) }
            }
            TextField("Grader's label (e.g. 9.5, Pristine 10)", text: gradeLabel)
            TextField("Cert number", text: certNumber)
        } header: {
            Text("Slab")
        } footer: {
            if !hidesPrices, let note = draft.entry().slabPriceNote(price, psaWhole: true) { Text(note) }
        }
    }

    private var gradeLabel: Binding<String> {
        Binding(get: { draft.gradeLabel ?? "" }, set: { draft.gradeLabel = $0.isEmpty ? nil : $0 })
    }

    private var certNumber: Binding<String> {
        Binding(get: { draft.certNumber ?? "" }, set: { draft.certNumber = $0.isEmpty ? nil : $0 })
    }
}
