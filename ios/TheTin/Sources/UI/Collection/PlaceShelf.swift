import SwiftUI

struct BinderRoute: Hashable { let id: String }
/// Someone else's binder, opened from a link.
struct SharedBinderRoute: Hashable { let list: BinderList }

/// The binders, or the display cases, on the tin's own screen: side by side under the dividers, with
/// a "New" at the end (Tomas, 2026-12-31: "it should show under dividers as “Binders” where you can
/// see them, not as a new screen"). Real binders and ones that exist only in the app stand together;
/// what differs is only whether a copy can be filed in a pocket.
///
/// How one looks is `PlaceTile`; this only lines them up.
struct PlaceShelf: View {
    let title: String
    let places: [Place]
    let model: CollectionModel
    let store: CatalogStore
    let open: (String) -> Void
    let new: () -> Void
    @Binding var editing: Place?
    @Binding var deleting: Place?
    @ScaledMetric(relativeTo: .subheadline) private var width: CGFloat = 124

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(alignment: .top, spacing: 12) {
                    ForEach(places) { tile($0).frame(width: min(width, 190)) }
                    Button(action: new) {
                        RoundedRectangle(cornerRadius: 8)
                            .strokeBorder(.secondary, style: StrokeStyle(lineWidth: 1.5, dash: [5]))
                            .aspectRatio(PlaceTile.ratio, contentMode: .fit)
                            .overlay { Image(systemName: "plus").font(.title3).foregroundStyle(.secondary) }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .frame(width: min(width, 190))
                    .accessibilityLabel(places.first?.isCase == true ? "New display case" : "New binder")
                }
            }
        }
    }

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

/// One binder or display case, standing up, with how full it is under it.
struct PlaceTile: View {
    static let ratio: CGFloat = 0.78
    let place: Place
    let model: CollectionModel
    let store: CatalogStore

    var body: some View {
        let pockets = BinderPages.pockets(place, entries: model.entries)
        let detail = Self.detail(pockets)
        VStack(spacing: 6) {
            if place.isCase { DisplayCaseTile(place: place, pockets: pockets) }
            else { SavedBinderCover(binder: place, store: store) }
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
        .aspectRatio(PlaceTile.ratio, contentMode: .fit)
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
