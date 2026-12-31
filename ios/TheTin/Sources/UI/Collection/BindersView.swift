import SwiftUI

struct BindersRoute: Hashable {
    /// Just the display cases, from their own tile on the Tin tab.
    var casesOnly = false
}
struct BinderRoute: Hashable { let id: String }
/// Someone else's binder, opened from a link.
struct SharedBinderRoute: Hashable { let list: BinderList }

/// Every binder, as covers on a shelf (#196). Real binders and ones that exist only in the app
/// stand side by side; what differs is only whether a copy can be filed in a pocket.
struct BindersView: View {
    let model: CollectionModel
    let store: CatalogStore
    /// Opened from the tin's Display cases tile: cases without the binders, under their own name.
    var casesOnly = false
    @State private var creating = false
    @State private var creatingCase = false
    @State private var importing = false
    @State private var editing: Place?
    @State private var deleting: Place?

    var body: some View {
        let binders = casesOnly ? [] : model.places.binders
        let cases = model.places.displayCases
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 16, alignment: .top)], spacing: 20) {
                ForEach(binders) { shelved($0) }
                if !cases.isEmpty {
                    Section {
                        ForEach(cases) { shelved($0) }
                    } header: {
                        if !casesOnly {
                            Text("Display cases").font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                                .accessibilityAddTraits(.isHeader)
                        }
                    }
                }
            }
            .padding()
            .frame(maxWidth: 900)
            .frame(maxWidth: .infinity)
        }
        .overlay {
            if casesOnly && cases.isEmpty {
                ContentUnavailableView {
                    Label("No display cases yet", systemImage: icon(.display))
                } description: {
                    Text("Set one up with the rows and columns of your real case, then choose what stands in each spot.")
                } actions: {
                    Button("New display case") { creatingCase = true }.buttonStyle(.borderedProminent)
                }
            } else if binders.isEmpty && cases.isEmpty {
                ContentUnavailableView {
                    Label("No binders yet", systemImage: "book.closed")
                } description: {
                    Text("Lay out a set, a Pokémon or anything you like, page by page. Pockets you can't fill yet show the card that belongs there.")
                } actions: {
                    Button("New binder") { creating = true }.buttonStyle(.borderedProminent)
                    Button("New display case") { creatingCase = true }
                    Button("Import a list") { importing = true }
                }
            }
        }
        .navigationTitle(casesOnly ? "Display cases" : "Binders")
        .toolbar {
            Menu {
                if !casesOnly {
                    Button { creating = true } label: { Label("New binder", systemImage: "book.closed") }
                }
                Button { creatingCase = true } label: { Label("New display case", systemImage: icon(.display)) }
                if !casesOnly {
                    Button { importing = true } label: { Label("Import a list", systemImage: "square.and.arrow.down") }
                }
            } label: { Label(casesOnly ? "Add a display case" : "Add a binder", systemImage: "plus") }
        }
        .sheet(isPresented: $creating) { BinderEditSheet(model: model, store: store, binder: nil) }
        .sheet(isPresented: $creatingCase) {
            NavigationStack { PlaceEditor(model: model, place: nil, newKind: .display) }
        }
        .sheet(isPresented: $importing) { BinderImportSheet(model: model, store: store) }
        .sheet(item: $editing) { place in
            if place.isCase { NavigationStack { PlaceEditor(model: model, place: place) } }
            else { BinderEditSheet(model: model, store: store, binder: place) }
        }
        .binderDeleteAlert($deleting, model: model)
    }

    private func shelved(_ place: Place) -> some View {
        let word = place.kind.label.lowercased()
        return NavigationLink(value: BinderRoute(id: place.id)) { tile(place) }
            .buttonStyle(.plain)
            .contextMenu {
                Button { editing = place } label: { Label("Edit \(word)", systemImage: "pencil") }
                Button(role: .destructive) { deleting = place } label: { Label("Delete \(word)", systemImage: "trash") }
            }
    }

    private func tile(_ binder: Place) -> some View {
        let pockets = BinderPages.pockets(binder, entries: model.entries)
        let detail = Self.detail(pockets)
        return VStack(spacing: 6) {
            if binder.isCase { DisplayCaseTile(place: binder, pockets: pockets) }
            else { SavedBinderCover(binder: binder, store: store) }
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

/// A display case on the shelf: its own grid in miniature, a filled spot for every card that's there,
/// with its name under it. Shapes, not art: at this size ten columns of cards are only noise.
private struct DisplayCaseTile: View {
    let place: Place
    let pockets: [BinderPocket]

    var body: some View {
        let shape = place.shape ?? .default
        VStack(spacing: 8) {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                ForEach(0..<shape.rows, id: \.self) { row in
                    GridRow {
                        ForEach(0..<shape.cols, id: \.self) { col in spot(row * shape.cols + col) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Text(place.name).font(.footnote.weight(.semibold)).lineLimit(1)
        }
        .padding(12)
        .aspectRatio(0.78, contentMode: .fit)
        .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 8))
        .accessibilityHidden(true)
    }

    private func spot(_ i: Int) -> some View {
        let pocket = pockets.indices.contains(i) ? pockets[i] : nil
        return RoundedRectangle(cornerRadius: 2)
            .fill(pocket?.copy == nil ? AnyShapeStyle(.clear) : AnyShapeStyle(DividerPalette.color(for: place.id)))
            .overlay {
                RoundedRectangle(cornerRadius: 2)
                    .strokeBorder(.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: pocket?.copy == nil ? [2] : []))
            }
            .aspectRatio(0.717, contentMode: .fit)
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
            Button("Delete \(binder.kind.label.lowercased())", role: .destructive) { delete(binder) }
            Button("Cancel", role: .cancel) {}
        } message: { binder in
            Text(message(binder))
        }
    }

    private func message(_ binder: Place) -> String {
        if binder.isCase { return "Its layout goes with it. The cards stay in your tin." }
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
