import SwiftUI

/// Records that a copy has left the collection: when it went, and what you got for it.
///
/// Deliberately its own sheet rather than two more fields on `EntryFormView`. Marking a card gone
/// is a moment — you've just come back from a meetup — and it should be one gesture from the row,
/// not a trip through a form whose other eight fields you don't want to touch. It's also the
/// gesture that has to feel unmistakably *different* from Remove, which sits next to it and used
/// to be the only way to express this.
struct MarkSoldSheet: View {
    let card: CardRecord?
    let entry: CollectionEntry
    /// Current market value of the row, when the catalog can price it exactly — shown so you can
    /// see what you got against what it was worth, at the moment you type the number.
    /// In the display currency.
    var marketValue: Money?
    /// How many copies went, when, the amount, and the currency the amount was typed in.
    let onSave: (Int, Date, Double?, Currency) async -> Void

    @Environment(\.dismiss) private var dismiss
    /// How many of the row went. Starts at one: saying "all three" is two more taps, and getting it
    /// wrong the other way took the whole stack out of the tin.
    @State private var copies = 1
    @State private var soldAt = Date()
    @State private var amountText = ""
    @FocusState private var amountFocused: Bool

    private var isStack: Bool { entry.qty > 1 }
    /// What those copies cost, grading included: their share of the row, split the way saving will
    /// split it.
    private var paid: Double? { CopySplit.take(copies, from: entry, newId: "").part.paidWithGrading }
    /// The row's market value, for just those copies.
    private var market: Money? { marketValue?.scaled(by: Double(copies) / Double(max(entry.qty, 1))) }
    private var amount: Double? { EntryFormView.parseAmount(amountText) }
    /// The copy's own currency once it has an amount (paid, fee); else the display currency.
    private var currency: Currency { entry.typingCurrency(display: MoneyContext.current.display) }

    var body: some View {
        Form {
            Section {
                LabeledContent("Card", value: card?.name ?? entry.cardId)
                LabeledContent("Copy", value: sleeveText)
            }
            if isStack {
                Section {
                    Stepper("How many: \(copies) of \(entry.qty)", value: $copies, in: 1...entry.qty)
                } footer: {
                    Text(stackNote)
                }
            }
            Section {
                DatePicker("Gone on", selection: $soldAt, displayedComponents: .date)
                TextField("What you got (\(currency.code))", text: $amountText)
                    .keyboardType(.decimalPad)
                    .focused($amountFocused)
            } footer: {
                // Traded and gifted cards are the common case in this hobby and neither has a
                // cash figure. The copy is still gone; we just can't say what it realised.
                Text((copies > 1 ? "The total for all \(copies). " : "") + "Leave the amount empty for a trade or a gift.")
            }
            if let paid, let amount, amount > 0 {
                Section {
                    // Paid and got are both typed in the copy's currency: compared as typed.
                    LabeledContent((entry.gradingFeeUsd ?? 0) > 0 ? "You paid, with grading" : "You paid",
                                   value: MoneyFormat.plain(paid, currency))
                    let change = amount - paid
                    LabeledContent("Realised") {
                        Text("\(change >= 0 ? "+" : "−")\(MoneyFormat.plain(abs(change), currency))")
                            .foregroundStyle(change >= 0 ? Color.statusPositive : Color.statusNegative)
                            .monospacedDigit()
                    }
                }
            } else if let market {
                Section {
                    LabeledContent("Market value", value: MoneyContext.current.text(market))
                }
            }
            Section {
                Text(copies == 1
                     ? "This copy stops counting toward your tin's value and keeps its history. It isn't deleted."
                     : "These copies stop counting toward your tin's value and keep their history. They aren't deleted.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Sold or traded")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    Task {
                        await onSave(copies, soldAt, amount, currency)
                        dismiss()
                    }
                }
            }
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel") { dismiss() }
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { amountFocused = false }
            }
        }
    }

    private var stackNote: String {
        let left = entry.qty - copies
        guard left > 0 else { return "All of them leave your tin." }
        let stays = left == 1 ? "The other one stays in your tin." : "The other \(left) stay in your tin."
        // What was recorded about one card in the stack can't follow an unknown copy out.
        let keeps = !(entry.photos?.isEmpty ?? true) || entry.centering != nil || entry.copyId != nil
            || !(entry.certNumber ?? "").isEmpty || !(entry.events ?? []).isEmpty
        return stays + (keeps ? " Photos, ID, cert number and history stay with what you keep." : "")
    }

    /// Same vocabulary as the row it was opened from, so there's no doubt which copy this is.
    private var sleeveText: String {
        var parts = ["×\(entry.qty)"]
        if let v = entry.variantValue { parts.append(v.label) }
        if let g = entry.gradeValue { parts.append(g.label) }
        else if let c = entry.condition { parts.append(c) }
        return parts.joined(separator: " · ")
    }
}
