import SwiftUI

// From a card in a list to the card's page: the picture you tapped grows into the page and shrinks
// back into its place when you leave (Tomas, 2026-12-31: "I don't like the hard push from a card in a
// list into a new screen, can we animate it?"). The system's own zoom, as on the Tin tab (`TinZoom`),
// so the back button, the edge swipe and pulling the page down all shrink it. iOS 17 and Reduce Motion
// slide as before, and so does a card opened by a link, a toast or a scan, which grew out of nothing.
//
// A screen with cards on it says `.cardZoomSpace()` once, links with `CardLink`, and marks the picture
// with `.growsIntoCardPage()`. Leave one out and the card still opens, with the plain push.

/// Which picture a card page grew out of. Travels on the route (`CardID.zoom`), so the page closes
/// into the picture that opened it even when the same card is on the screen twice.
struct CardZoom: Hashable {
    /// One per picture on a screen: a copy's id for a card you own, otherwise the card's own.
    let key: String
    /// One per screen, so a divider open twice in the same stack isn't one set of pictures.
    let space: Namespace.ID
}

extension EnvironmentValues {
    @Entry var cardZoomSpace: Namespace.ID? = nil
    /// Set on a link's label, for the picture inside it.
    @Entry var cardZoom: CardZoom? = nil
    /// Set by `.buildsCardPages()`.
    @Entry var cardPages: CardPages? = nil
}

/// What a card's page needs, for the screens whose links build it themselves.
struct CardPages {
    let store: CatalogStore
    let collection: CollectionModel?
    let wants: WantsModel?

    @MainActor @ViewBuilder func page(_ cardId: String, highlight: CardHighlight?) -> some View {
        if let card = try? store.card(id: cardId) {
            CardDetailView(model: CardDetailModel(store: store, card: card, history: CatalogPriceHistory(store: store)),
                           store: store, collection: collection, wants: wants, highlight: highlight)
        }
    }
}

/// A link to a card's page that the picture in its label grows into.
struct CardLink<Label: View>: View {
    private let cardId: String
    private let highlight: CardHighlight?
    private let key: String
    private let label: Label
    @Environment(\.cardZoomSpace) private var space
    @Environment(\.cardPages) private var pages

    /// `key` tells two links to one card on one screen apart.
    init(_ cardId: String, highlight: CardHighlight? = nil, key: String? = nil, @ViewBuilder label: () -> Label) {
        self.cardId = cardId
        self.highlight = highlight
        self.key = key ?? cardId
        self.label = label()
    }

    /// A copy you own: opens on its printing and condition.
    init(copy: CollectionEntry, @ViewBuilder label: () -> Label) {
        self.init(copy.cardId, highlight: CardHighlight(entry: copy), key: copy.id, label: label)
    }

    var body: some View {
        if let pages {
            CardPageLink(key: key) { pages.page(cardId, highlight: highlight) } label: { label }
        } else {
            let zoom = space.map { CardZoom(key: key, space: $0) }
            NavigationLink(value: CardID(raw: cardId, highlight: highlight, zoom: zoom)) {
                label.environment(\.cardZoom, zoom)
            }
        }
    }
}

/// `CardLink` for the screens that can't count on the stack knowing the `CardID` route, and so build
/// the page themselves.
struct CardPageLink<Page: View, Label: View>: View {
    let key: String
    @ViewBuilder let page: () -> Page
    @ViewBuilder let label: () -> Label
    @Environment(\.cardZoomSpace) private var space

    var body: some View {
        let zoom = space.map { CardZoom(key: key, space: $0) }
        NavigationLink {
            BuiltWhenShown(build: page).cardPageZoom(zoom)
        } label: {
            label().environment(\.cardZoom, zoom)
        }
    }
}

/// `NavigationLink(destination:)` builds its page along with the link, and a card's page reads the
/// catalog to be built: a list would do that for every card in it.
private struct BuiltWhenShown<Page: View>: View {
    let build: () -> Page
    var body: some View { build() }
}

extension View {
    /// For a screen pushed as a view (`NavigationLink { }`, `navigationDestination(isPresented:)`) and
    /// not as a route. Its card links must not be routes either: the stack puts a route's page under a
    /// screen pushed that way, so the card would only show once you went back.
    func buildsCardPages(store: CatalogStore, collection: CollectionModel?, wants: WantsModel?) -> some View {
        environment(\.cardPages, CardPages(store: store, collection: collection, wants: wants))
    }

    /// Keeps this screen's pictures apart from those of every other screen. The nearest one counts, so
    /// a row that may repeat a card from the row above has its own.
    func cardZoomSpace() -> some View { modifier(CardZoomSpace()) }

    /// The picture that grows, inside a `CardLink`. Elsewhere it does nothing.
    ///
    /// - Parameters:
    ///   - key: for a picture outside its link, the link's own key.
    ///   - fill: laid behind it while it grows, for a row of words that has no picture.
    func growsIntoCardPage(_ key: String? = nil, cornerRadius: CGFloat = 8, fill: Color? = nil) -> some View {
        modifier(CardZoomSource(key: key, cornerRadius: cornerRadius, fill: fill))
    }

    /// On the card's page. nil, for a page that nothing on the screen opened, leaves the plain push.
    func cardPageZoom(_ zoom: CardZoom?) -> some View { modifier(CardPageZoom(zoom: zoom)) }
}

private struct CardZoomSpace: ViewModifier {
    @Namespace private var space
    func body(content: Content) -> some View { content.environment(\.cardZoomSpace, space) }
}

private struct CardZoomSource: ViewModifier {
    let key: String?
    let cornerRadius: CGFloat
    let fill: Color?
    @Environment(\.cardZoom) private var link
    @Environment(\.cardZoomSpace) private var space

    func body(content: Content) -> some View {
        let zoom = key.flatMap { key in space.map { CardZoom(key: key, space: $0) } } ?? link
        if #available(iOS 18.0, *), let zoom {
            content.matchedTransitionSource(id: zoom.key, in: zoom.space) {
                $0.background(fill ?? .clear).clipShape(RoundedRectangle(cornerRadius: cornerRadius))
            }
        } else {
            content
        }
    }
}

private struct CardPageZoom: ViewModifier {
    let zoom: CardZoom?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        if #available(iOS 18.0, *), let zoom, !reduceMotion {
            content.navigationTransition(.zoom(sourceID: zoom.key, in: zoom.space))
        } else {
            content
        }
    }
}
