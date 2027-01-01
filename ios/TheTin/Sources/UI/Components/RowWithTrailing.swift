import SwiftUI

/// The words of a list row and what stands at its end: a price, mostly.
///
/// At the accessibility text sizes a phone hasn't the width for both side by side: "Charizard ex"
/// came out as "Ch…" and its price broke in the middle of the number. There the price goes under
/// the words instead, on one line of its own.
///
/// It goes inside the row's own `HStack`, after the picture. At ordinary sizes it adds no container:
/// words, spacer and price are that `HStack`'s own children, with its spacing and alignment, so the
/// row is laid out exactly as if they had been written there.
struct RowWithTrailing<Words: View, Trailing: View>: View {
    private let minGap: CGFloat?
    private let words: Words
    private let trailing: Trailing
    @Environment(\.dynamicTypeSize) private var typeSize

    /// `minGap`: the least the spacer between the two may shrink to; nil is the system's own.
    init(minGap: CGFloat? = nil, @ViewBuilder words: () -> Words, @ViewBuilder trailing: () -> Trailing) {
        self.minGap = minGap
        self.words = words()
        self.trailing = trailing()
    }

    var body: some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 4) {
                words
                HStack(spacing: 8) { trailing }
                    .lineLimit(1)
                    .minimumScaleFactor(RowFit.smallestAmount)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            words
            Spacer(minLength: minGap)
            trailing
        }
    }
}

/// A price over its change, for the end of a row: lined up on the right beside the words, and on
/// the left once `RowWithTrailing` has put it under them.
struct TrailingColumn<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content
    @Environment(\.dynamicTypeSize) private var typeSize

    init(spacing: CGFloat = 2, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    var body: some View {
        VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: spacing) { content }
    }
}

enum RowFit {
    /// How far an amount may shrink to stay on one line at the accessibility sizes. Half of the
    /// largest size is still larger than ordinary text.
    static let smallestAmount = 0.5

    /// How many lines a name in a row may take: as designed at ordinary sizes, and as many as it
    /// needs at the accessibility ones.
    static func nameLines(_ ordinary: Int, largeType: Bool) -> Int? { largeType ? nil : ordinary }
}

extension View {
    /// The name in a row: `lines` at ordinary text sizes, whole at the accessibility ones.
    func rowName(lines: Int) -> some View { modifier(RowName(lines: lines)) }

    /// A number that is never broken over two lines at the accessibility text sizes; it shrinks
    /// instead. Nothing changes at ordinary sizes.
    func wholeAmount() -> some View { modifier(WholeAmount()) }
}

private struct RowName: ViewModifier {
    let lines: Int
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        content.lineLimit(RowFit.nameLines(lines, largeType: typeSize.isAccessibilitySize))
    }
}

private struct WholeAmount: ViewModifier {
    @Environment(\.dynamicTypeSize) private var typeSize

    func body(content: Content) -> some View {
        if typeSize.isAccessibilitySize {
            // The priority is for an amount with words beside it: they give way first.
            content.lineLimit(1).minimumScaleFactor(RowFit.smallestAmount).layoutPriority(1)
        } else {
            content
        }
    }
}
