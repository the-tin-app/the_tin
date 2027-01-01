import SwiftUI

struct DividerSettingsRequest: Identifiable {
    /// nil = a new smart divider.
    var group: CardGroup?
    var id: String { group?.id ?? "new-smart" }
}

/// A divider's settings: its color, and a smart divider's rule or an ordinary divider's default place.
struct DividerSettingsSheet: View {
    let model: CollectionModel
    let store: CatalogStore
    let group: CardGroup?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var rule = DividerRule()
    @State private var minValueText = ""
    @State private var defaultPlaceId = ""
    @State private var tag: String?
    /// nil = nobody has picked one: a new divider gets one no other has.
    @State private var color: Int?
    @State private var populated = false

    private var isSmart: Bool { group?.isSmart ?? true }

    var body: some View {
        Form {
            TextField("Name", text: $name)
            Section {
                ColorSwatches(chosen: color) { color = $0 }
            } header: { Text("Color") } footer: {
                if group == nil { Text("Pick one, or it gets a color no other divider has.") }
            }
            if isSmart {
                Section {
                    TextField("Worth at least (USD)", text: $minValueText).keyboardType(.decimalPad)
                    optionalPicker("Rarity", values: rarities, selection: $rule.rarity)
                    optionalPicker("Type", values: types, selection: $rule.type)
                    if !tags.isEmpty { optionalPicker("Tag", values: tags, selection: $tag) }
                    Toggle("Graded only", isOn: flag(\.gradedOnly))
                    Picker("Grader", selection: $rule.grader) {
                        Text("Any").tag(String?.none)
                        ForEach(GradingCompany.allCases) { Text($0.label).tag(String?.some($0.rawValue)) }
                    }
                    if !model.places.physical.isEmpty {
                        Picker("Kept in", selection: $rule.placeId) {
                            Text("Anywhere").tag(String?.none)
                            ForEach(model.places.physical) { Text($0.name).tag(String?.some($0.id)) }
                        }
                    }
                    Toggle("For trade only", isOn: flag(\.forTradeOnly))
                    Toggle("Away for grading only", isOn: flag(\.awayForGradingOnly))
                } header: { Text("Shows every card that matches") } footer: {
                    Text("A smart divider fills itself and never moves a card — a card can be in it and behind an ordinary divider at once.")
                }
            } else if !model.places.physical.isEmpty {
                Section {
                    Picker("New cards go in", selection: $defaultPlaceId) {
                        Text("Nowhere in particular").tag("")
                        ForEach(model.places.physical) { Text($0.name).tag($0.id) }
                    }
                } footer: {
                    Text("Cards you add behind this divider are recorded as kept there. Cards already here don't change.")
                }
            }
        }
        .navigationTitle(group == nil ? "New smart divider" : "Divider settings")
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || (isSmart && built.isEmpty && tag == nil))
            }
        }
        .onAppear {
            guard !populated else { return }
            populated = true
            name = group?.name ?? ""
            color = group?.tint
            rule = group?.rule ?? DividerRule()
            minValueText = AmountText.field(rule.minValueUsd)
            defaultPlaceId = group?.defaultPlaceId ?? ""
            // As the tin spells it now, so the picker shows it ticked.
            tag = group?.ruleTag.map { saved in
                model.usedTags.first { CardTags.key($0) == CardTags.key(saved) } ?? saved
            }
        }
    }

    private var built: DividerRule {
        var r = rule
        r.minValueUsd = AmountText.parse(minValueText, saved: group?.rule?.minValueUsd)
        return r
    }

    private func flag(_ key: WritableKeyPath<DividerRule, Bool?>) -> Binding<Bool> {
        Binding(get: { rule[keyPath: key] == true }, set: { rule[keyPath: key] = $0 ? true : nil })
    }

    private func optionalPicker(_ title: String, values: [String], selection: Binding<String?>) -> some View {
        Picker(title, selection: selection) {
            Text("Any").tag(String?.none)
            ForEach(values, id: \.self) { Text($0).tag(String?.some($0)) }
        }
    }

    private var tinCards: [CardRecord] { (try? store.cards(ids: Array(Set(model.entries.map(\.cardId))))) ?? [] }
    private var rarities: [String] { Array(Set(tinCards.compactMap(\.rarity))).sorted() }
    private var types: [String] { Array(Set(tinCards.flatMap(\.types))).sorted() }

    /// The rule's own tag stays offered after the last card carrying it has gone, so opening the
    /// sheet can't silently drop the condition.
    private var tags: [String] {
        CardTags.make(model.usedTags + [tag, group?.ruleTag].compactMap { $0 }, known: model.usedTags)?.names ?? []
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        Task {
            if var g = group {
                g.name = trimmed
                g.tint = color
                if g.isSmart { g.rule = built; g.ruleTag = tag } else { g.defaultPlaceId = defaultPlaceId.isEmpty ? nil : defaultPlaceId }
                await model.saveGroup(g)
            } else {
                _ = await model.createSmartGroup(name: trimmed, rule: built, tag: tag, color: color)
            }
            dismiss()
        }
    }
}
