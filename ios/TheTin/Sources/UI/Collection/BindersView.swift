import SwiftUI

struct BindersRoute: Hashable {}
struct BinderRoute: Hashable { let id: String }
/// Someone else's binder, opened from a link.
struct SharedBinderRoute: Hashable { let list: BinderList }

/// Every binder, as covers on a shelf (#196). Real binders and ones that exist only in the app
/// stand side by side; what differs is only whether a copy can be filed in a pocket.
struct BindersView: View {
    let model: CollectionModel
    let store: CatalogStore
    @State private var creating = false
    @State private var importing = false
    @State private var editing: Place?
    @State private var deleting: Place?

    var body: some View {
        let binders = model.places.binders
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(binders) { binder in
                    NavigationLink(value: BinderRoute(id: binder.id)) { tile(binder) }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button { editing = binder } label: { Label("Edit binder", systemImage: "pencil") }
                            Button(role: .destructive) { deleting = binder }
                                label: { Label("Delete binder", systemImage: "trash") }
                        }
                }
            }
            .padding()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if binders.isEmpty {
                ContentUnavailableView {
                    Label("No binders yet", systemImage: "book.closed")
                } description: {
                    Text("Lay out a set, a Pokémon or anything you like, page by page. Pockets you can't fill yet show the card that belongs there.")
                } actions: {
                    Button("New binder") { creating = true }.buttonStyle(.borderedProminent)
                    Button("Import a list") { importing = true }
                }
            }
        }
        .navigationTitle("Binders")
        .toolbar {
            Menu {
                Button { creating = true } label: { Label("New binder", systemImage: "book.closed") }
                Button { importing = true } label: { Label("Import a list", systemImage: "square.and.arrow.down") }
            } label: { Label("Add a binder", systemImage: "plus") }
        }
        .sheet(isPresented: $creating) { BinderEditSheet(model: model, store: store, binder: nil) }
        .sheet(isPresented: $importing) { BinderImportSheet(model: model, store: store) }
        .sheet(item: $editing) { BinderEditSheet(model: model, store: store, binder: $0) }
        .binderDeleteAlert($deleting, model: model)
    }

    private func tile(_ binder: Place) -> some View {
        let pockets = BinderPages.pockets(binder, entries: model.entries)
        let detail = Self.detail(pockets)
        return VStack(spacing: 6) {
            SavedBinderCover(binder: binder, store: store)
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(binder.name), \(detail)")
        .accessibilityAddTraits(.isButton)
    }

    /// "72 of 102" once there's a plan; before that, what's filed in it.
    static func detail(_ pockets: [BinderPocket]) -> String {
        if let p = BinderPages.progress(pockets) { return "\(p.have) of \(p.planned)" }
        let filed = pockets.filter(\.isFiled).count
        return filed == 0 ? "Empty" : "\(filed) \(filed == 1 ? "card" : "cards")"
    }
}

extension View {
    /// Asks before a binder goes. A shared binder's link is taken down first; if that fails nothing
    /// is deleted, because the binder is the only thing that can still take the link down.
    func binderDeleteAlert(_ deleting: Binding<Place?>, model: CollectionModel,
                           onDeleted: @escaping () -> Void = {}) -> some View {
        modifier(BinderDeleteAlert(deleting: deleting, model: model, onDeleted: onDeleted))
    }
}

private struct BinderDeleteAlert: ViewModifier {
    @Binding var deleting: Place?
    let model: CollectionModel
    let onDeleted: () -> Void
    @Environment(AppModel.self) private var app: AppModel?

    func body(content: Content) -> some View {
        content.alert("Delete “\(deleting?.name ?? "")”?",
                      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                      presenting: deleting) { binder in
            Button("Delete binder", role: .destructive) { delete(binder) }
            Button("Cancel", role: .cancel) {}
        } message: { binder in
            Text(message(binder))
        }
    }

    private func message(_ binder: Place) -> String {
        let shared = app?.binderShares.link(binder.id) != nil
        return "Its pages and plan go with it. The cards stay in your tin."
            + (shared ? " Its shared link stops working." : "")
    }

    private func delete(_ binder: Place) {
        Task {
            do { try await app?.binderShares.stop(binder.id) } catch {
                model.writeError = .init(message: "The binder is still shared, because its link couldn't be taken down. Nothing was deleted. Check your connection and try again.")
                return
            }
            await model.deletePlace(id: binder.id)
            onDeleted()
        }
    }
}
