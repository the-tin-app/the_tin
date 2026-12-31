import SwiftUI

/// A binder standing on the shelf: a flat pastel cover with a card's art or the owner's photo on
/// it, and its name on a penned label.
struct BinderCoverView: View {
    let name: String
    let color: Color
    var card: CardRecord? = nil
    var photo: UIImage? = nil

    var body: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(color)
            .overlay {
                if let photo {
                    Image(uiImage: photo).resizable().scaledToFill()
                } else if let card {
                    CardImageView(card: card, quality: "low")
                        .padding(.leading, 12)
                        .padding(EdgeInsets(top: 12, leading: 16, bottom: 40, trailing: 16))
                }
            }
            // The spine, so a flat rectangle reads as something that opens.
            .overlay(alignment: .leading) { Color.black.opacity(0.12).frame(width: 10) }
            .overlay(alignment: .bottom) { label }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .aspectRatio(0.78, contentMode: .fit)
            .accessibilityHidden(true)
    }

    private var label: some View {
        Text(name.isEmpty ? " " : name)
            .font(.system(.footnote, design: .serif).italic().weight(.semibold))
            .foregroundStyle(.black.opacity(0.7))
            .lineLimit(1)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .frame(maxWidth: .infinity)
            .background(Color(red: 0.98, green: 0.96, blue: 0.90), in: RoundedRectangle(cornerRadius: 4))
            .padding(EdgeInsets(top: 0, leading: 18, bottom: 10, trailing: 8))
    }
}

/// `BinderCoverView` for a saved binder, or one being edited: looks its art and photo up.
struct SavedBinderCover: View {
    let binder: Place
    let store: CatalogStore
    @State private var photo: UIImage?

    var body: some View {
        BinderCoverView(name: binder.name, color: Self.color(binder),
                        card: binder.cover?.cardId.flatMap { try? store.card(id: $0) }, photo: photo)
            .task(id: binder.cover?.photo) {
                guard let file = binder.cover?.photo else { photo = nil; return }
                let id = binder.id
                photo = await Task.detached(priority: .userInitiated) {
                    PhotoStore.default().image(entryId: id, file: file)
                }.value
            }
    }

    static func color(_ binder: Place) -> Color {
        if let i = binder.cover?.color, DividerPalette.colors.indices.contains(i) { return DividerPalette.colors[i] }
        return DividerPalette.color(for: binder.id)
    }
}
