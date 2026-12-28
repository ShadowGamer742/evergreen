import SwiftUI

/// Shadow's look: a dark sky, and an eclipse whose light runs out with your 7 days.
/// Every color is written out here so nothing depends on system tints.
enum Theme {
    static let sky = Color(red: 0.035, green: 0.035, blue: 0.055)
    static let card = Color(red: 0.090, green: 0.088, blue: 0.118)
    static let raised = Color(red: 0.150, green: 0.146, blue: 0.188)
    static let line = Color.white.opacity(0.09)
    static let text = Color(red: 0.965, green: 0.950, blue: 0.925)
    static let muted = Color(red: 0.720, green: 0.700, blue: 0.750)
    static let ember = Color(red: 1.000, green: 0.655, blue: 0.330)
    static let flare = Color(red: 1.000, green: 0.880, blue: 0.690)
    static let danger = Color(red: 1.000, green: 0.450, blue: 0.450)

    static func light(_ freshness: Double) -> Color {
        freshness > 0.3 ? ember : danger
    }
}

struct Sky: View {
    var body: some View {
        ZStack {
            Theme.sky
            RadialGradient(colors: [Theme.ember.opacity(0.13), .clear],
                           center: UnitPoint(x: 0.5, y: 0.16), startRadius: 20, endRadius: 420)
        }
        .ignoresSafeArea()
    }
}

/// The sun behind the moon. `fraction` is how much of the ring is still lit.
struct Eclipse: View {
    let fraction: Double
    var tint = Theme.ember
    var width: CGFloat = 7
    var spinning = false
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var turn = false

    private var lit: some Shape { Circle().trim(from: 0, to: max(0.012, min(1, fraction))) }
    private var stroke: StrokeStyle { StrokeStyle(lineWidth: width, lineCap: .round) }

    var body: some View {
        ZStack {
            Circle().stroke(Theme.raised, lineWidth: width * 0.5)
            lit.stroke(tint, style: stroke).blur(radius: width * 2.4).opacity(0.75)
            lit.stroke(tint, style: stroke).blur(radius: width * 0.7).opacity(0.8)
            lit.stroke(LinearGradient(colors: [Theme.flare, tint], startPoint: .top, endPoint: .bottom), style: stroke)
        }
        .rotationEffect(.degrees(-90))
        .rotationEffect(.degrees(spinning && turn && !still ? 360 : 0))
        .animation(spinning && !still ? .linear(duration: 2.4).repeatForever(autoreverses: false) : .default, value: turn)
        .animation(.easeOut(duration: 0.8), value: fraction)
        .onAppear { turn = spinning }
        .onChange(of: spinning) { _, now in turn = now }
        .accessibilityHidden(true)
    }
}

struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 14) { content }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.line))
    }
}

/// Main action: solid light, dark text.
struct BrightButton: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(Theme.sky)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 12)
            .background(LinearGradient(colors: [Theme.flare, Theme.ember], startPoint: .top, endPoint: .bottom),
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Everything else you can tap.
struct DarkButton: ButtonStyle {
    var tint = Theme.text

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(tint)
            .lineLimit(1).minimumScaleFactor(0.8)
            .frame(maxWidth: .infinity, minHeight: 52)
            .padding(.horizontal, 12)
            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Theme.line))
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

/// Always shown in full.
struct Note: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(Theme.muted)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct Heading: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.title3.weight(.semibold)).foregroundStyle(Theme.text)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func darkField() -> some View {
        self.font(.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 14)
            .frame(minHeight: 50)
            .background(Theme.sky, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Theme.line))
    }
}

struct Screen<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text(title)
                    .font(.system(.largeTitle, design: .default, weight: .bold).width(.expanded))
                    .foregroundStyle(Theme.text)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
                content
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 28)
            .frame(maxWidth: 620)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Sky())
    }
}
