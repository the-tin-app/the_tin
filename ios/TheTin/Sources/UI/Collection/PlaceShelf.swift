import SwiftUI

struct BinderRoute: Hashable { let id: String }
/// Someone else's binder, opened from a link.
struct SharedBinderRoute: Hashable { let list: BinderList }

/// The binders, or the display cases, on the tin's own screen: side by side under the dividers, with
/// a "New" at the end (Tomas, 2026-12-31: "it should show under dividers as “Binders” where you can
/// see them, not as a new screen"). Real binders and ones that exist only in the app stand together;
/// what differs is only whether a copy can be filed in a pocket.
///
/// How one looks is `PlaceTile`; this only lines them up, standing on one line.
struct PlaceShelf: View {
    let title: String
    let places: [Place]
    let model: CollectionModel
    let store: CatalogStore
    let open: (String) -> Void
    let new: () -> Void
    @Binding var editing: Place?
    @Binding var deleting: Place?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TinSectionTitle(title: title) { TinNewButton(name: isCases ? "New display case" : "New binder", action: new) }
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .bottom, spacing: isCases ? 14 : 12) {
                    ForEach(places) { tile($0) }
                }
            }
            .scrollClipDisabled()
        }
    }

    private var isCases: Bool { places.first?.isCase == true }

    private func tile(_ place: Place) -> some View {
        let word = place.kind.label.lowercased()
        return Button { open(place.id) } label: { PlaceTile(place: place, model: model, store: store) }
            .pressableTile()
            .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 8))
            .contextMenu {
                Button { editing = place } label: { Label("Edit \(word)", systemImage: "pencil") }
                Button(role: .destructive) { deleting = place } label: { Label("Delete \(word)", systemImage: "trash") }
            }
            .tinZoomSource(.binder(place.id), cornerRadius: 8)
    }
}

/// "+ New" at the end of a section's title.
struct TinNewButton: View {
    let name: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Label("New", systemImage: "plus").labelStyle(.titleAndIcon) }
            .buttonStyle(.borderless)
            .accessibilityLabel(name)
    }
}

/// One binder or display case, standing up, with how full it is under it.
struct PlaceTile: View {
    let place: Place
    let model: CollectionModel
    let store: CatalogStore
    @ScaledMetric(relativeTo: .subheadline) private var binderWidth: CGFloat = 116

    var body: some View {
        let pockets = BinderPages.pockets(place, entries: model.entries)
        let detail = Self.detail(pockets)
        VStack(spacing: 6) {
            if place.isCase {
                DisplayCaseTile(place: place, pockets: pockets, store: store)
            } else {
                SavedBinderCover(binder: place, store: store, pages: pockets.count / max(place.perPage, 1))
                    .frame(width: min(binderWidth, 190))
            }
            Text(detail).font(.caption).foregroundStyle(.secondary).monospacedDigit()
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(place.name), \(detail)")
        .accessibilityAddTraits(.isButton)
    }

    /// "72 of 102" once there's a plan; before that, what's filed in it.
    static func detail(_ pockets: [BinderPocket]) -> String {
        if let p = BinderPages.progress(pockets) { return "\(p.have) of \(p.planned)" }
        let filed = pockets.filter(\.isFiled).count
        return filed == 0 ? "Empty" : "\(filed) \(filed == 1 ? "card" : "cards")"
    }
}

/// Editing and deleting from the shelves. Hung off the screen's root: a sheet attached to a shelf
/// would go when the shelf scrolls away.
struct PlaceShelfSheets: ViewModifier {
    let model: CollectionModel
    let store: CatalogStore
    @Binding var editing: Place?
    @Binding var deleting: Place?

    func body(content: Content) -> some View {
        content
            .sheet(item: $editing) { place in
                if place.isCase { NavigationStack { PlaceEditor(model: model, place: place) } }
                else { BinderEditSheet(model: model, store: store, binder: place) }
            }
            .binderDeleteAlert($deleting, model: model)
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
