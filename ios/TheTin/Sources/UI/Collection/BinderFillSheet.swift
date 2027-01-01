import SwiftUI

struct BinderFillRequest: Identifiable {
    let group: CardGroup
    var id: String { group.id }
}

/// "Put these cards in a binder…" — a divider's cards into a binder's pockets, in an order, with a
/// preview of every page before anything changes (`BinderFill`). Tomas, 2026-12-23: "How do I turn
/// an existing divider into a binder that I can organize and map?"
struct BinderFillSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    let group: CardGroup
    @Environment(\.dismiss) private var dismiss

    /// "" = a new binder, made when the owner confirms.
    @State private var binderId = ""
    @State private var newName = ""
    @State private var rows = 3
    @State private var cols = 3
    @State private var options = BinderFill.Options()
    @State private var makeHome = true
    @State private var working = false
    @State private var populated = false
    /// The id a new binder will get, fixed for the sheet so the preview and the write agree.
    @State private var newBinderId = UUID().uuidString

    static let orders: [TinSort] = [.setOldest, .setNewest, .dex, .name, .newest, .value]

    private var binders: [Place] { model.places.physical.binders }

    private var target: Place {
        if let p = binders.first(where: { $0.id == binderId }) { return p }
        return model.tinted(Place(id: newBinderId, name: newName.trimmingCharacters(in: .whitespaces), kind: .binder,
                     shape: BinderShape(rows: rows, cols: cols),
                     sortOrder: (model.places.map(\.sortOrder).max() ?? -1) + 1, createdAt: Date()))
    }

    var body: some View {
        let binder = target
        let plan = model.binderFillPlan(divider: group.id, binder: binder, options: options)
        NavigationStack {
            Form {
                Section("Binder") {
                    Picker("Put them in", selection: $binderId) {
                        Text("A new binder").tag("")
                        ForEach(binders) { Text($0.name).tag($0.id) }
                    }
                    if binderId.isEmpty {
                        TextField("Name", text: $newName)
                        Stepper("Rows: \(rows)", value: $rows, in: BinderShape.range)
                        Stepper("Columns: \(cols)", value: $cols, in: BinderShape.range)
                    }
                }
                Section {
                    Picker("Order", selection: $options.order) {
                        ForEach(Self.orders) { Text($0.rawValue).tag($0) }
                    }
                    Stepper("Start on page \(options.startPage + 1)", value: $options.startPage, in: 0...499)
                    Toggle("One pocket per copy", isOn: $options.splitStacks)
                    Toggle("Also move cards kept somewhere else", isOn: $options.moveFiledElsewhere)
                    if !group.isSmart {
                        Toggle("New cards behind \(group.name) go here too", isOn: $makeHome)
                    }
                } footer: {
                    Text("Pockets that already hold a card are skipped, never doubled up. "
                         + (options.splitStacks ? "A ×3 takes three pockets." : "A ×3 goes in the binder without a pocket."))
                }
                Section {
                    summary(plan)
                    if !plan.placements.isEmpty {
                        NavigationLink("See the pages") {
                            BinderFillPreview(model: model, store: store, binder: binder, plan: plan)
                        }
                    }
                } header: { Text("What will happen") }
            }
            .navigationTitle("Put in a binder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(plan.cardCount == 0 ? "File" : "File \(plan.cardCount)") { apply(plan, binder: binder) }
                        .disabled(working || plan.result.isEmpty || (binderId.isEmpty && binder.name.isEmpty))
                }
            }
            .onAppear {
                guard !populated else { return }
                populated = true
                // The divider's home binder if it has one, else the only binder, else a new one
                // named after the divider.
                if let home = group.defaultPlaceId, binders.contains(where: { $0.id == home }) { binderId = home }
                else if binders.count == 1 { binderId = binders[0].id }
                newName = group.name
            }
        }
    }

    @ViewBuilder private func summary(_ plan: BinderFill.Plan) -> some View {
        if plan.placements.isEmpty && plan.stacksUnpocketed.isEmpty {
            Text("Nothing to file — every card here is already in a pocket or kept somewhere else.")
                .foregroundStyle(.secondary)
        } else if let last = plan.lastPage, let first = plan.placements.map(\.page).min() {
            Text("\(plan.placements.count) \(plan.placements.count == 1 ? "card" : "cards") into "
                 + (first == last ? "page \(first + 1)" : "pages \(first + 1)–\(last + 1)"))
        }
        if plan.splitCount > 0 {
            Text("Stacks split into single copies: \(plan.splitCount) \(plan.splitCount == 1 ? "copy" : "copies") taken out")
                .foregroundStyle(.secondary)
        }
        if !plan.stacksUnpocketed.isEmpty {
            Text("\(plan.stacksUnpocketed.count) \(plan.stacksUnpocketed.count == 1 ? "stack goes" : "stacks go") in the binder without a pocket")
                .foregroundStyle(.secondary)
        }
        if !plan.alreadyHere.isEmpty {
            Text("Already in this binder, left where they are: \(plan.alreadyHere.count)").foregroundStyle(.secondary)
        }
        if !plan.keptElsewhere.isEmpty {
            Text("Kept somewhere else, left there: \(plan.keptElsewhere.count)").foregroundStyle(.secondary)
        }
    }

    private func apply(_ plan: BinderFill.Plan, binder: Place) {
        working = true
        Task {
            if binderId.isEmpty {
                guard await model.savePlace(binder) else { working = false; return }
            }
            await model.fillBinder(plan, binder: binder, divider: group, makeHome: makeHome && !group.isSmart)
            working = false
            dismiss()
        }
    }
}

/// The binder as it will be: every page the fill touches, new cards marked, cards already there
/// shown faded.
struct BinderFillPreview: View {
    let model: CollectionModel
    let store: CatalogStore
    let binder: Place
    let plan: BinderFill.Plan

    var body: some View {
        let shape = binder.shape ?? .default
        let existing = model.entries(atPlace: binder.id).filter { $0.place?.pocket != nil }
        let pages = Array(Set(plan.placements.map(\.page))).sorted()
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                ForEach(pages, id: \.self) { page in
                    Text("Page \(page + 1)").font(.headline)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: shape.cols), spacing: 6) {
                        ForEach(0..<(shape.rows * shape.cols), id: \.self) { pocket in
                            if let p = plan.placements.first(where: { $0.page == page && $0.pocket == pocket }) {
                                cell(p.entry.cardId, new: true)
                            } else if let e = existing.first(where: { $0.place?.page == page && $0.place?.pocket == pocket }) {
                                cell(e.cardId, new: false)
                            } else {
                                RoundedRectangle(cornerRadius: 4)
                                    .strokeBorder(.secondary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [4]))
                                    .aspectRatio(0.716, contentMode: .fit)
                                    .accessibilityLabel("Empty pocket")
                            }
                        }
                    }
                }
            }
            .padding()
        }
        .navigationTitle(binder.name.isEmpty ? "New binder" : binder.name)
    }

    @ViewBuilder private func cell(_ cardId: String, new: Bool) -> some View {
        if let card = try? store.card(id: cardId) {
            CardImageView(card: card, quality: "low")
                .aspectRatio(0.716, contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .opacity(new ? 1 : 0.35)
                .accessibilityLabel(new ? card.name : "\(card.name), already here")
        } else {
            RoundedRectangle(cornerRadius: 4).fill(.secondary.opacity(new ? 0.3 : 0.1))
                .aspectRatio(0.716, contentMode: .fit)
        }
    }
}
