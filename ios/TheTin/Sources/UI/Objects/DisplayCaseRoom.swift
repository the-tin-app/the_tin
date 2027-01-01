import SwiftUI

/// Every display case, one under the other in a dark room, starting with the one you tapped. Tap a
/// card to open it, or an empty spot to put one there.
struct DisplayCaseRoom: View {
    let model: CollectionModel
    let store: CatalogStore
    var wants: WantsModel? = nil
    let startId: String

    private struct Spot: Identifiable {
        let placeId: String
        let index: Int
        var id: String { "\(placeId)#\(index)" }
    }

    @Environment(\.dismiss) private var dismiss
    @State private var isOpen = false
    @State private var spot: Spot?
    @State private var creating = false
    @State private var editing: Place?
    @State private var deleting: Place?

    var body: some View {
        GeometryReader { geo in
            ScrollView {
                LazyVStack(spacing: 30) {
                    ForEach(cases) { place in
                        RoomCase(model: model, store: store, wants: wants, place: place,
                                 width: min(geo.size.width, 760) - 24, isOpen: isOpen,
                                 tap: { spot = Spot(placeId: place.id, index: $0) },
                                 edit: { editing = place }, delete: { deleting = place })
                    }
                }
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
            }
        }
        .background { ObjectColors.room.ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .cardZoomSpace()
        .opensAsObject($isOpen)
        .navigationTitle("Display cases")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(.dark, for: .navigationBar, .tabBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { creating = true } label: { Label("New display case", systemImage: "plus") }
            }
        }
        .sheet(item: $spot) {
            BinderPocketSheet(model: model, store: store, wants: wants, binderId: $0.placeId, index: $0.index)
        }
        .sheet(isPresented: $creating) { NavigationStack { PlaceEditor(model: model, place: nil, newKind: .display) } }
        .sheet(item: $editing) { place in NavigationStack { PlaceEditor(model: model, place: place) } }
        .binderDeleteAlert($deleting, model: model)
        // The last one is gone, and so is the room.
        .onChange(of: cases.isEmpty) { _, empty in if empty { dismiss() } }
    }

    /// The tapped case first, then the ones after it, then round to the ones before.
    private var cases: [Place] {
        let all = model.places.displayCases
        guard let i = all.firstIndex(where: { $0.id == startId }) else { return all }
        return Array(all[i...] + all[..<i])
    }
}

/// One case in the room, at the full width of the screen.
private struct RoomCase: View {
    let model: CollectionModel
    let store: CatalogStore
    let wants: WantsModel?
    let place: Place
    let width: CGFloat
    let isOpen: Bool
    let tap: (Int) -> Void
    let edit: () -> Void
    let delete: () -> Void
    @State private var cards: [String: CardRecord] = [:]
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .footnote) private var plate: CGFloat = 34

    var body: some View {
        let pockets = BinderPages.pockets(place, entries: model.entries)
        VStack(spacing: 4) {
            glassCase(pockets)
                // Walking up to the glass, and the lights coming on.
                .scaleEffect(isOpen || reduceMotion ? 1 : 0.9)
                .opacity(isOpen || !reduceMotion ? 1 : 0)
            footer(pockets)
        }
        .task(id: Set(pockets.compactMap(\.cardId))) {
            let found = await PocketCards.records(pockets, store)
            if !Task.isCancelled { cards = found }
        }
    }

    @ViewBuilder private func glassCase(_ pockets: [BinderPocket]) -> some View {
        let shape = place.shape ?? .default
        // Past seven columns a phone's width leaves less than a fingertip each, so the case keeps
        // its size and slides sideways instead.
        if shape.cols > 7, width < 560 {
            ScrollView(.horizontal) {
                filled(CaseMetrics(rows: shape.rows, cols: shape.cols, card: 56, rim: 10, plate: Double(plate)), pockets)
                    .padding(.horizontal, 12)
            }
        } else {
            // One or two cards across a whole screen would be posters. Nor taller than reads as a case.
            let most = Double(width) * (shape.cols < 3 ? 0.7 : 1)
            filled(CaseMetrics.fitting(rows: shape.rows, cols: shape.cols, width: most, rim: 10, plate: Double(plate)), pockets)
        }
    }

    private func filled(_ metrics: CaseMetrics, _ pockets: [BinderPocket]) -> some View {
        GlassCase(name: place.name, metrics: metrics, lit: isOpen || reduceMotion, minWidth: 180) { i in
            if pockets.indices.contains(i) {
                PocketButton(pocket: pockets[i], word: "spot", takeOut: takeOut, showPocket: { tap(i) }) {
                    BinderPocketCell(pocket: pockets[i], card: pockets[i].cardId.flatMap { cards[$0] },
                                     showsText: false, spot: place.spot(i))
                }
            }
        }
    }

    private func takeOut(_ copy: CollectionEntry) {
        Task { await model.file(copy, at: PlaceRef(placeId: place.id)) }
    }

    private func footer(_ pockets: [BinderPocket]) -> some View {
        let loose = BinderPages.loose(place, entries: model.entries)
        return HStack(spacing: 16) {
            Text(PlaceTile.detail(pockets)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
            if !loose.isEmpty {
                NavigationLink { BinderLooseCards(model: model, store: store, wants: wants, placeId: place.id) } label: {
                    Label("\(loose.cardCount) without a spot", systemImage: "tray").font(.footnote)
                }
            }
            Spacer()
            Menu {
                Button(action: edit) { Label("Edit display case", systemImage: "pencil") }
                Button(role: .destructive, action: delete) { Label("Delete display case", systemImage: "trash") }
            } label: {
                Image(systemName: "ellipsis.circle").font(.title3).frame(minWidth: 44, minHeight: 44)
            }
            .accessibilityLabel("Actions for \(place.name)")
        }
        .frame(width: width)
    }
}
