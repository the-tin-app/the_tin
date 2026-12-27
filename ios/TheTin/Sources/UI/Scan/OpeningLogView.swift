import SwiftUI

/// "I opened this box": the scan tray's cards become the box's pulls. Each is filed as pulled from
/// it, with its share of what the box cost (editable later on the card), and the box is marked
/// opened. Shows what the box cost against what came out of it.
struct OpeningLogView: View {
    @Bindable var staging: ScanStagingStore
    let collection: CollectionModel
    let store: CatalogStore
    @Environment(\.dismiss) private var dismiss
    @State private var boxId: String?
    @State private var logging = false
    @State private var records: [String: PriceRecord] = [:]

    private var boxes: [SealedEntry] { collection.sealed }
    private var box: SealedEntry? { boxes.first { $0.id == boxId } }
    private var pulls: Int { staging.drafts.reduce(0) { $0 + $1.qty } }

    var body: some View {
        // Both sides in the display currency: the box cost as typed (converted if typed in the
        // other one), the pulls at market — Cardmarket's all-languages price for a non-English
        // pull. With no rate and two currencies, "ahead/behind" is left out rather than guessed.
        let ctx = MoneyContext.current
        let cost = box.flatMap(OpeningLog.boxCost).map { ctx.money($0, box?.currencyValue ?? .usd) }
        let value = staging.drafts.compactMap { d -> Money? in
            let p = records[d.cardId]
            let unit = d.languageValue == .en ? ctx.market(p) : ctx.eur(p?.rawEur)
            return unit?.scaled(by: Double(d.qty))
        }.sum()
        let difference = cost.map { value - $0 }.flatMap { $0.single == nil ? nil : $0 }
        List {
            Section {
                if boxes.isEmpty {
                    Text("Add the box to your sealed products first, with what you paid, then log its opening here.")
                        .foregroundStyle(.secondary)
                }
                Picker("Box", selection: $boxId) {
                    Text("Choose…").tag(String?.none)
                    ForEach(boxes) { Text(boxName($0)).tag(String?.some($0.id)) }
                }
            } footer: {
                Text("The \(pulls) card\(pulls == 1 ? "" : "s") in your scan tray are logged as its pulls.")
            }
            if box != nil {
                Section("This opening") {
                    LabeledContent("Box cost", value: cost.map { ctx.text($0) } ?? "Not recorded")
                    if let cost, pulls > 0 {
                        LabeledContent("Cost per card", value: ctx.text(cost.scaled(by: 1 / Double(pulls))))
                    }
                    LabeledContent("Pulled value", value: ctx.text(value.isEmpty ? Money(0, ctx.display) : value))
                    if let difference, let d = difference.single {
                        LabeledContent(d.value >= 0 ? "Ahead by" : "Behind by",
                                       value: ctx.text(difference.scaled(by: d.value < 0 ? -1 : 1)))
                            .foregroundStyle(d.value >= 0 ? Color.primary : Color.statusNegative)
                    }
                }
                Section {
                    Button("Log the opening") { log() }.disabled(logging || pulls == 0)
                } footer: {
                    Text("Each card is saved as pulled from this box today, with its share of the box's price. Change any of them later on the card's edit screen.")
                }
            }
        }
        .navigationTitle("Box opening")
        .task(id: staging.drafts.map(\.cardId)) {
            let ids = Array(Set(staging.drafts.map(\.cardId)))
            records = (try? store.prices(cardIds: ids)) ?? [:]
        }
    }

    private func boxName(_ s: SealedEntry) -> String {
        let name = collection.sealedProduct(s)?.name ?? "Sealed product"
        return s.qty > 1 ? "\(name) (×\(s.qty))" : name
    }


    private func log() {
        guard let box else { return }
        logging = true
        let drafts = staging.drafts
        Task {
            let filed = await collection.logOpening(of: box, pulls: drafts)
            for id in filed { staging.remove(id: id) }
            logging = false
            if filed.count == drafts.count { dismiss() }
        }
    }
}
