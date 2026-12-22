import SwiftUI

/// Settings → Support → Leave a tip.
///
/// Reachable from Settings and from the few earned `SupportNote`s, never from a feed, a card or a
/// launch — the app's pitch is "no ads", and a prompt is an ad for ourselves. There is no meter
/// of what a person has given and no "supporter" state anywhere: the tip is a thank-you and
/// changes nothing in the app. Nothing on this screen may say or imply otherwise.
///
/// Layout: a heart and the story in two lines, the one-time amounts as three tappable cards, the
/// monthly option as a wider card that is plainly a subscription (a renewing badge, "/ month",
/// where to cancel), and the honest cost breakdown underneath for whoever wants to check the ask.
///
/// **The moment after a tip** is the one place the app celebrates: the heart at the top becomes a
/// thank-you, a short burst of hearts rises from it, and a success haptic plays. A cancelled
/// purchase says nothing (the model reports no banner for it); a failed one is a calm line and a
/// soft tick, never red. Reduce Motion keeps every state and drops the movement.
///
/// Presentation only — `TipJarModel` and the store are untouched, so the products, the prices and
/// the purchase flow are exactly what they were.
struct TipJarView: View {
    let model: TipJarModel

    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.tipJarStill) private var still
    private var reduceMotion: Bool { systemReduceMotion || still }
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var appeared = false
    /// The option the person last tapped, so the thank-you can say "monthly" or not.
    @State private var lastTapped: TipOption?
    /// Bumped on every thank-you: drives the heart's bounce and restarts the burst.
    @State private var thanks = 0
    @State private var burstStart: Date?
    /// Where the thank-you heart is on screen, so the burst rises from it wherever the page is scrolled.
    @State private var heroFrame: CGRect = .zero

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView {
                VStack(spacing: 24) {
                    hero.reveal(appeared, step: 0)

                    switch model.state {
                    case .idle, .loading:
                        HStack(spacing: 10) { ProgressView(); Text("Loading…").foregroundStyle(.secondary) }
                            .frame(maxWidth: .infinity, minHeight: 120)
                    case .unavailable:
                        Text("Tips aren't available right now.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 120)
                    case .ready(let options):
                        optionCards(options)
                    }

                    if model.banner == .failed {
                        failureNote
                            .transition(.opacity.combined(with: .move(edge: .top)))
                    }

                    costs.reveal(appeared, step: 3)

                    Text("Tips are optional and unlock nothing — The Tin works exactly the same either way.")
                        .font(.footnote).foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .reveal(appeared, step: 4)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 20)
                .animation(reduceMotion ? nil : .smooth, value: model.banner)
            }
            .background(Color(.systemGroupedBackground))

            if let burstStart, !reduceMotion {
                HeartBurst(start: burstStart, origin: burstOrigin)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .ignoresSafeArea()
            }
        }
        .navigationTitle("Leave a tip")
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.load() }
        .onAppear {
            if reduceMotion { appeared = true } else { withAnimation { appeared = true } }
        }
        .onChange(of: model.banner) { _, banner in
            switch banner {
            case .thanks:
                thanks += 1
                burstStart = .now
                AccessibilityNotification.Announcement("Thank you — that genuinely helps.").post()
            case .failed:
                AccessibilityNotification.Announcement("That didn't go through, and you haven't been charged.").post()
            case nil:
                break
            }
        }
        // The burst is a one-shot: take it off the screen once it has played.
        .task(id: thanks) {
            guard thanks > 0 else { return }
            try? await Task.sleep(for: .seconds(HeartBurst.duration + 0.2))
            if !Task.isCancelled { burstStart = nil }
        }
        // A haptic marks a state change the person caused: a purchase starting, finishing, failing.
        .sensoryFeedback(.impact(weight: .light), trigger: model.purchasing) { _, now in now != nil }
        .sensoryFeedback(.success, trigger: model.banner) { _, now in now == .thanks }
        .sensoryFeedback(.warning, trigger: model.banner) { _, now in now == .failed }
    }

    // MARK: Hero

    @ViewBuilder private var hero: some View {
        if model.banner == .thanks {
            VStack(spacing: 10) {
                HeartMark(size: 84, glow: true)
                    .symbolEffect(.bounce, value: thanks)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.5).combined(with: .opacity))
                Text("Thank you")
                    .font(.system(.largeTitle, design: .rounded, weight: .bold))
                Text(thanksLine)
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { heroFrame = proxy.frame(in: .global) }
                        .onChange(of: proxy.frame(in: .global)) { _, frame in heroFrame = frame }
                }
            }
            .accessibilityElement(children: .combine)
        } else {
            VStack(spacing: 10) {
                HeartMark(size: 64, glow: false)
                Text("Keep The Tin running")
                    .font(.system(.title, design: .rounded, weight: .bold))
                Text("The Tin is free and nothing in it is ever locked — tipping or not, it works the same. Tips pay the bills and fund what gets built next.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
    }

    /// The centre of the thank-you heart (84 pt disc under 8 pt of padding), in screen coordinates.
    private var burstOrigin: CGPoint {
        heroFrame == .zero ? CGPoint(x: 196, y: 200) : CGPoint(x: heroFrame.midX, y: heroFrame.minY + 8 + 42)
    }

    private var thanksLine: String {
        if lastTapped?.isRecurring == true {
            return "Your monthly tip is set up. It covers the recurring bills, and you can cancel any time in your Apple ID subscriptions. Nothing changes in the app — it was always free."
        }
        return "That genuinely helps keep The Tin running. Nothing changes in the app — it was always free."
    }

    // MARK: Options

    @ViewBuilder private func optionCards(_ options: [TipOption]) -> some View {
        let once = options.filter { !$0.isRecurring }
        let monthly = options.filter(\.isRecurring)

        if !once.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("One time").sectionLabel()
                // Three across is right until the text gets big; then each card takes a full row.
                let layout = typeSize.isAccessibilitySize
                    ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                layout {
                    ForEach(Array(once.enumerated()), id: \.element.id) { index, option in
                        Button { tap(option) } label: {
                            AmountCard(price: option.price,
                                       title: shortTitle(option),
                                       symbol: Self.symbol(index: index, of: once.count),
                                       emphasized: once.count == 3 && index == 1,
                                       busy: model.purchasing == option.id)
                        }
                        .buttonStyle(TipCardStyle())
                        .disabled(model.purchasing != nil)
                        .accessibilityLabel("\(shortTitle(option)) tip, \(option.price), one time")
                    }
                }
            }
            .reveal(appeared, step: 1)
        }

        if !monthly.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Or monthly").sectionLabel()
                ForEach(monthly) { option in
                    Button { tap(option) } label: {
                        MonthlyCard(price: option.price, busy: model.purchasing == option.id)
                    }
                    .buttonStyle(TipCardStyle())
                    .disabled(model.purchasing != nil)
                    .accessibilityLabel("Monthly tip, \(option.price) every month")
                    .accessibilityHint("A subscription. Cancel any time in your Apple ID subscriptions.")
                }
                Text("Monthly tips are the biggest help — they cover the recurring bills.")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            .reveal(appeared, step: 2)
        }
    }

    private func tap(_ option: TipOption) {
        lastTapped = option
        Task { await model.tip(option) }
    }

    private static func symbol(index: Int, of count: Int) -> String {
        guard count == 3 else { return "heart.fill" }
        return ["cup.and.saucer.fill", "gift.fill", "sparkles"][index]
    }

    /// "Small Tip" → "Small": the section label already says what this is.
    private func shortTitle(_ option: TipOption) -> String {
        option.title.replacingOccurrences(of: " Tip", with: "")
    }

    // MARK: Failure

    /// Calm on purpose: nothing was charged, nobody did anything wrong, so no red and no alert.
    private var failureNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.circle")
                .foregroundStyle(.secondary)
            Text("That didn't go through, and you haven't been charged. Try again in a moment.")
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .accessibilityElement(children: .combine)
    }

    // MARK: Costs

    private var costs: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Where it goes").sectionLabel()
            VStack(spacing: 0) {
                ForEach(SupportCosts.lines, id: \.name) { line in
                    HStack {
                        Text(line.name)
                        Spacer()
                        Text(line.amount).monospacedDigit().foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 10)
                    Divider()
                }
                HStack {
                    Text("Total").fontWeight(.semibold)
                    Spacer()
                    Text(SupportCosts.totalText).fontWeight(.semibold).monospacedDigit()
                }
                .padding(.vertical, 10)
            }
            .padding(.horizontal, 16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            Text("With enough supporters there's a good roadmap of new features to build. Until then this just keeps the lights on.")
                .font(.footnote).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Pieces

/// The heart: a warm gradient disc with the glyph on it. `glow` adds the halo for the thank-you.
private struct HeartMark: View {
    let size: CGFloat
    let glow: Bool

    var body: some View {
        ZStack {
            Circle()
                .fill(TipPalette.gradient)
                .frame(width: size, height: size)
                .shadow(color: TipPalette.shadow.opacity(glow ? 0.45 : 0.25), radius: glow ? 22 : 10, y: 6)
            Image(systemName: "heart.fill")
                .font(.system(size: size * 0.46, weight: .semibold))
                .foregroundStyle(.white)
        }
        .accessibilityHidden(true)
    }
}

private struct AmountCard: View {
    let price: String
    let title: String
    let symbol: String
    let emphasized: Bool
    let busy: Bool

    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(emphasized ? Color.white : Color.statusWishlist)
                .frame(minHeight: 24)
            ZStack {
                Text(price)
                    .font(.system(.title2, design: .rounded, weight: .bold))
                    .monospacedDigit()
                    .minimumScaleFactor(0.7).lineLimit(1)
                    .opacity(busy ? 0 : 1)
                if busy { ProgressView().tint(emphasized ? .white : nil) }
            }
            Text(title)
                .font(.footnote.weight(.medium))
                .opacity(0.85)
        }
        .foregroundStyle(emphasized ? Color.white : Color.primary)
        .frame(maxWidth: .infinity, minHeight: 112)
        .padding(.vertical, 6)
        .background {
            if emphasized {
                RoundedRectangle(cornerRadius: 20, style: .continuous).fill(TipPalette.gradient)
            } else {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            }
        }
        .overlay {
            if !emphasized {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06))
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// Wider and darker than the one-time cards, with a renewing glyph, "/ month" and the cancel
/// line on the card itself: nobody should find out it is a subscription after tapping it.
private struct MonthlyCard: View {
    let price: String
    let busy: Bool

    var body: some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Label("Monthly", systemImage: "arrow.triangle.2.circlepath")
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 10).padding(.vertical, 4)
                    .background(.white.opacity(0.2), in: Capsule())
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(price)
                        .font(.system(.title, design: .rounded, weight: .bold))
                        .monospacedDigit()
                    Text("/ month").font(.subheadline.weight(.medium)).opacity(0.9)
                }
                Text("Cancel any time in your Apple ID subscriptions.")
                    .font(.caption).opacity(0.9)
            }
            Spacer(minLength: 8)
            if busy {
                ProgressView().tint(.white)
            } else {
                Image(systemName: "chevron.right").font(.body.weight(.semibold)).opacity(0.8)
            }
        }
        .foregroundStyle(.white)
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(TipPalette.gradient, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

/// Deep rose to violet. White text clears 5:1 on both ends (checked), which a bare `.pink` would not.
private enum TipPalette {
    static let rose = Color(red: 0.78, green: 0.10, blue: 0.33)
    static let violet = Color(red: 0.45, green: 0.12, blue: 0.55)
    static let gradient = LinearGradient(colors: [rose, violet], startPoint: .topLeading, endPoint: .bottomTrailing)
    static let shadow = rose
}

/// Press-in with a spring; the card is the whole target. Reduce Motion drops the movement and
/// keeps a brightness change so the press still reads.
private struct TipCardStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.tipJarStill) private var still
    private var reduceMotion: Bool { systemReduceMotion || still }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.96 : 1)
            .opacity(configuration.isPressed ? 0.85 : 1)
            .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.35), value: configuration.isPressed)
    }
}

private extension View {
    /// Fades and lifts a block in, staggered by `step`. Reduce Motion shows it at once.
    func reveal(_ shown: Bool, step: Int) -> some View {
        modifier(Reveal(shown: shown, step: step))
    }

    func sectionLabel() -> some View {
        font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
            .textCase(.uppercase)
            .padding(.leading, 4)
    }
}

private struct Reveal: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.tipJarStill) private var still
    private var reduceMotion: Bool { systemReduceMotion || still }
    let shown: Bool
    let step: Int

    func body(content: Content) -> some View {
        content
            .opacity(shown || reduceMotion ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 16)
            .animation(reduceMotion ? nil : .spring(duration: 0.55, bounce: 0.2).delay(Double(step) * 0.07), value: shown)
    }
}

extension EnvironmentValues {
    /// Draws the tip screen in its settled state with no movement, exactly as Reduce Motion does.
    /// The system flag can't be set from outside, so previews and snapshot tests use this one.
    @Entry var tipJarStill: Bool = false
}

// MARK: - Celebration

/// A short burst of hearts and sparks rising from behind the thank-you heart.
///
/// Deterministic: each particle's path comes from its index, so the same burst can be rendered at
/// any instant (the snapshot test and the preview use `elapsed`). It is drawn in one `Canvas`, so
/// thirty particles cost one view, and it removes itself after `duration`.
struct HeartBurst: View {
    static let duration: Double = 2.0

    var start: Date = .now
    /// Screen coordinates the particles fly out from.
    var origin: CGPoint
    /// Render exactly this far into the burst instead of following the clock.
    var elapsed: Double?

    var body: some View {
        if let elapsed {
            Canvas { context, size in Self.draw(&context, origin: origin, t: elapsed) }
        } else {
            TimelineView(.animation) { timeline in
                Canvas { context, size in
                    Self.draw(&context, origin: origin, t: timeline.date.timeIntervalSince(start))
                }
            }
        }
    }

    private static let tints: [Color] = [
        Color(red: 1.00, green: 0.30, blue: 0.45),
        Color(red: 0.95, green: 0.55, blue: 0.75),
        Color(red: 0.62, green: 0.35, blue: 0.85),
        Color(red: 1.00, green: 0.78, blue: 0.30),
    ]

    private static func draw(_ context: inout GraphicsContext, origin: CGPoint, t: Double) {
        guard t >= 0, t < duration else { return }
        let count = 30
        for i in 0..<count {
            // A cheap, stable spread from the index alone.
            let a = Double((i * 7919) % 1000) / 1000
            let b = Double((i * 104_729) % 1000) / 1000
            let angle = (-.pi / 2) + (a - 0.5) * 2.4            // fan upward
            let speed = 150 + 210 * b
            let life = 1.2 + 0.7 * a
            guard t < life else { continue }
            let x = origin.x + cos(angle) * speed * t
            let y = origin.y + sin(angle) * speed * t + 260 * t * t   // gravity pulls them back down
            let fade = 1 - pow(t / life, 2)
            let scale = 0.7 + 0.8 * b
            var layer = context
            layer.opacity = max(0, fade)
            layer.translateBy(x: x, y: y)
            layer.rotate(by: .degrees((a - 0.5) * 80 * t))
            let tint = tints[i % tints.count]
            if i % 3 == 0 {
                layer.fill(Path(ellipseIn: CGRect(x: -3 * scale, y: -3 * scale, width: 6 * scale, height: 6 * scale)),
                           with: .color(tint))
            } else {
                layer.scaleBy(x: scale, y: scale)
                var glyph = layer.resolve(Image(systemName: i % 3 == 1 ? "heart.fill" : "sparkle"))
                glyph.shading = .color(tint)
                layer.draw(glyph, at: .zero)
            }
        }
    }
}
