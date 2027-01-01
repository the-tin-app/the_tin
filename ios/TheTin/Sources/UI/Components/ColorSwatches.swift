import SwiftUI

/// The palette to pick a color from, the same for a divider, a binder and a deck box.
struct ColorSwatches: View {
    let chosen: Int?
    let pick: (Int) -> Void

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 4)], spacing: 4) {
            ForEach(DividerPalette.colors.indices, id: \.self) { i in
                Button { pick(i) } label: {
                    Circle().fill(DividerPalette.colors[i]).frame(width: 32, height: 32)
                        .overlay {
                            if chosen == i {
                                Image(systemName: "checkmark").font(.caption.bold()).foregroundStyle(.black.opacity(0.7))
                            }
                        }
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)   // without it, one tap in a Form row fires every button in the row
                .accessibilityLabel(TinColors.names[i])
                .accessibilityAddTraits(chosen == i ? .isSelected : [])
            }
        }
    }
}
