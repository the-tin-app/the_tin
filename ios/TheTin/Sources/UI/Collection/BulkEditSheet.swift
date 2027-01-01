import SwiftUI

/// Set the same facts on many cards at once — "I got all of these at the show on the 14th".
///
/// Mirrors `EntryFormView`'s Acquisition section field for field, with one difference that governs
/// the whole screen: **every control has a "Leave unchanged" state and starts in it.** Opening this
/// sheet and tapping Apply must be incapable of writing anything. A blank text field here means
/// "keep what's there", not "erase it" — clearing a field stays a single-card edit, where you can
/// see the one row you're emptying.
struct BulkEditSheet: View {
    let entries: [CollectionEntry]
    /// Every tag in the tin, so an existing one is picked rather than typed again.
    var knownTags: [String] = []
    let onApply: (BulkEdit) async -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var setDate = false
    @State private var acquiredAt = Date()
    @State private var acquiredFrom = ""
    @State private var acquiredVia: AcquiredVia?
    @State private var priceText = ""
    @State private var priceIsLot = false
    @State private var amountCurrency = MoneyContext.current.display
    @State private var condition: CardCondition?
    @State private var variant: CardVariant?
    @State private var forTrade: Bool?
    @State private var addTags: [String] = []
    @State private var removeTags: [String] = []
    @FocusState private var fieldFocused: Bool

    var body: some View {
        Form {
            // `header:` rather than `Section("Acquisition") { … } footer: { … }` — there is no
            // `Section(_:content:footer:)`, and with a title string in that position the compiler
            // reads the String as the CONTENT and reports it three types away from the mistake.
            Section {
                Picker("How acquired", selection: $acquiredVia) {
                    Text("Leave unchanged").tag(AcquiredVia?.none)
                    ForEach(AcquiredVia.allCases) { Text($0.label).tag(AcquiredVia?.some($0)) }
                }
                Toggle("Set acquired date", isOn: $setDate)
                if setDate {
                    DatePicker("Date", selection: $acquiredAt, displayedComponents: .date)
                }
                TextField("Acquired from (shop, show, trade…)", text: $acquiredFrom)
                    .focused($fieldFocused)
            } header: {
                Text("Acquisition")
            } footer: {
                Text("Blank fields are left as they are.")
            }
            Section {
                TextField("Amount (\(amountCurrency.code))", text: $priceText)
                    .keyboardType(.decimalPad)
                    .focused($fieldFocused)
                Picker("Amount in", selection: $amountCurrency) {
                    ForEach(Currency.allCases) { Text($0.label).tag($0) }
                }
                // Segmented, and always visible rather than revealed by typing: which of the two a
                // number means is the whole question, and finding out after the fact costs you the
                // cost basis on every card in the selection.
                Picker("Meaning", selection: $priceIsLot) {
                    Text("Each card").tag(false)
                    Text("Total for lot").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } header: {
                Text("Price paid")
            } footer: {
                Text(priceIsLot
                     ? "Split across the \(cardCount) by quantity — the shares add up to exactly what you typed."
                     : "Each card gets this amount, multiplied by how many copies that row holds.")
            }
            Section {
                Picker("Condition", selection: $condition) {
                    Text("Leave unchanged").tag(CardCondition?.none)
                    ForEach(CardCondition.allCases) { Text($0.rawValue).tag(CardCondition?.some($0)) }
                }
                // The four finishes only. A catalog print run names ONE card's printing, so
                // offering it across a mixed selection would mis-value everything else in it.
                Picker("Printing", selection: $variant) {
                    Text("Leave unchanged").tag(CardVariant?.none)
                    ForEach(CardVariant.allCases) { Text($0.label).tag(CardVariant?.some($0)) }
                }
                Picker("Available to trade", selection: $forTrade) {
                    Text("Leave unchanged").tag(Bool?.none)
                    Text("Yes").tag(Bool?.some(true))
                    Text("No").tag(Bool?.some(false))
                }
            } header: {
                Text("Copy details")
            } footer: {
                if gradedCount > 0, condition != nil {
                    // Said here rather than silently skipped: the rule is right, but a count that
                    // doesn't match what you selected reads as a bug unless the screen explains it.
                    Text("A graded card's condition is its grade, so \(gradedCount == 1 ? "1 slab" : "\(gradedCount) slabs") in this selection keep theirs.")
                }
            }
            tagsSection
            Section {
                Text(summary).font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Edit \(cardCount)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Apply") {
                    let edit = edit
                    Task {
                        await onApply(edit)
                        dismiss()
                    }
                }
                .disabled(edit.isEmpty)
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { fieldFocused = false }
            }
        }
    }

    /// Tags the selected cards already carry: the only ones there are to take off.
    private var carriedTags: [String] { CardTags.used(in: entries) }

    private var tagsSection: some View {
        Section {
            TagPickerRow(label: "Add tags", known: knownTags, selected: $addTags)
            if !carriedTags.isEmpty {
                TagPickerRow(label: "Remove tags", known: carriedTags, selected: $removeTags,
                             allowsNew: false)
            }
        } header: {
            Text("Tags")
        } footer: {
            Text("Cards keep the tags they already have.")
        }
    }

    private var edit: BulkEdit {
        let amount = EntryFormView.parseAmount(priceText)
        return BulkEdit(
            acquiredAt: setDate ? acquiredAt : nil,
            acquiredFrom: acquiredFrom.trimmingCharacters(in: .whitespaces).isEmpty
                ? nil : acquiredFrom.trimmingCharacters(in: .whitespaces),
            acquiredVia: acquiredVia,
            price: amount.map { priceIsLot ? .lot($0) : .each($0) },
            currency: amountCurrency,
            condition: condition,
            variant: variant,
            forTrade: forTrade,
            addTags: addTags,
            removeTags: removeTags)
    }

    /// What Apply is about to do, in cards. The overwrite count is the point of this line: your
    /// placeholder dates are exactly the thing you came here to replace, but a real cost basis
    /// typed in one at a time is exactly the thing you didn't.
    private var summary: String {
        guard !edit.isEmpty else { return "Nothing selected to change yet." }
        let replaced = edit.overwrites(in: entries)
        let untagged = edit.untags(in: entries)
        var parts = ["Applies to \(cardCount)."]
        if replaced > 0 {
            parts.append("\(replaced) already \(replaced == 1 ? "has a value" : "have values") that will be replaced.")
        }
        if untagged > 0 { parts.append("\(untagged) \(untagged == 1 ? "loses" : "lose") a tag.") }
        let kept = edit.keepsPrice(in: entries)
        if kept > 0 {
            parts.append("\(kept) \(kept == 1 ? "keeps its" : "keep their") price: \(kept == 1 ? "its" : "their") grading fee is in another currency.")
        }
        if parts.count == 1 { parts.append("Nothing will be overwritten.") }
        return parts.joined(separator: " ")
    }

    private var cardCount: String { "\(entries.cardCount) \(entries.cardCount == 1 ? "card" : "cards")" }
    private var gradedCount: Int { entries.filter { $0.grade != nil }.cardCount }
}
