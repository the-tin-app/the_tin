import SwiftUI

/// Tick the tags a copy carries, or add a new one. Shared by the card form and the bulk edit sheet.
///
/// A pushed list rather than a menu, so several can be ticked in one visit, and stock rows with
/// checkmarks rather than coloured chips: a tag is a word, not a second set of cover colours.
struct TagPickerView: View {
    let title: String
    /// Tags already in the tin, offered first so the same word is picked rather than typed again.
    let known: [String]
    @Binding var selected: [String]
    /// Off when choosing tags to take off: there is nothing to invent.
    var allowsNew = true
    var footer: String? = nil

    @State private var newTag = ""
    @FocusState private var fieldFocused: Bool

    /// Known tags plus any just typed here, one row each.
    private var offered: [String] { CardTags.make(known + selected, known: known)?.names ?? [] }

    var body: some View {
        List {
            if allowsNew {
                Section {
                    HStack {
                        TextField("New tag", text: $newTag)
                            .focused($fieldFocused)
                            .submitLabel(.done)
                            .onSubmit(add)
                        Button("Add", action: add)
                            .disabled(CardTags.clean(newTag) == nil)
                    }
                } footer: {
                    if let footer { Text(footer) }
                }
            }
            if !offered.isEmpty {
                Section { ForEach(offered, id: \.self) { row($0) } }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        // Typing a tag and going straight back means "this one", not "never mind".
        .onDisappear(perform: add)
    }

    private func isOn(_ tag: String) -> Bool {
        selected.contains { CardTags.key($0) == CardTags.key(tag) }
    }

    private func row(_ tag: String) -> some View {
        Button { toggle(tag) } label: {
            HStack {
                Text(tag).foregroundStyle(Color.primary)
                Spacer()
                if isOn(tag) { Image(systemName: "checkmark").foregroundStyle(.tint) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isOn(tag) ? .isSelected : [])
    }

    private func toggle(_ tag: String) {
        if isOn(tag) {
            selected.removeAll { CardTags.key($0) == CardTags.key(tag) }
        } else {
            selected = CardTags.make(selected + [tag], known: known)?.names ?? []
        }
    }

    private func add() {
        guard CardTags.clean(newTag) != nil else { return }
        selected = CardTags.make(selected + [newTag], known: known)?.names ?? []
        newTag = ""
    }
}

/// A row that opens the picker and says what is chosen: "Tags   OG collection, Sell first".
struct TagPickerRow: View {
    let label: String
    let known: [String]
    @Binding var selected: [String]
    var allowsNew = true
    var footer: String? = nil

    var body: some View {
        NavigationLink {
            TagPickerView(title: label, known: known, selected: $selected,
                          allowsNew: allowsNew, footer: footer)
        } label: {
            LabeledContent(label, value: selected.isEmpty ? "None" : selected.joined(separator: ", "))
        }
    }
}

/// The tags on an owned copy, under its other details. Draws nothing for a copy with none.
struct TagLine: View {
    let tags: [String]

    var body: some View {
        if !tags.isEmpty {
            // Text with an inline symbol, not a Label: a Label's icon column pushes the words out
            // of line with the captions above it.
            Text("\(Image(systemName: "tag")) \(tags.joined(separator: " · "))")
                .font(.caption2).foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityLabel("Tagged \(tags.joined(separator: ", "))")
        }
    }
}
