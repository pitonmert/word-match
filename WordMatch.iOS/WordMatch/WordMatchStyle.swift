import SwiftUI

enum MatchTheme {
    static let petrol = Color(red: 1/255, green: 59/255, blue: 71/255)
    static let mint = Color(red: 83/255, green: 246/255, blue: 206/255)

    static let canvas = adaptive(0xF1F7F7, 0x061F26)
    static let surface = adaptive(0xFFFFFF, 0x103039)
    static let ink = adaptive(0x073741, 0xF1FBFA)
    static let muted = adaptive(0x49676D, 0xA3C2C4)
    static let accent = adaptive(0x006D61, 0x53F6CE)
    static let line = adaptive(0xD7E6E6, 0x294952)
    static let warning = adaptive(0x945300, 0xFFCA74)
    static let error = adaptive(0xB83245, 0xFF96A0)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(uiColor: UIColor { traits in
            let rgb = traits.userInterfaceStyle == .dark ? dark : light
            return UIColor(
                red: CGFloat(rgb >> 16) / 255,
                green: CGFloat(rgb >> 8 & 255) / 255,
                blue: CGFloat(rgb & 255) / 255,
                alpha: 1
            )
        })
    }
}

struct BrandMark: View {
    let size: CGFloat

    var body: some View {
        Image("BrandMark")
            .resizable()
            .frame(width: size, height: size)
            .clipShape(.rect(cornerRadius: size * 0.24))
            .overlay {
                RoundedRectangle(cornerRadius: size * 0.24)
                    .strokeBorder(.white.opacity(0.12))
            }
            .accessibilityHidden(true)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var onPetrol = false
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let useMint = onPetrol || scheme == .dark
        let shape = RoundedRectangle(cornerRadius: 18)
        configuration.label
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(useMint ? MatchTheme.petrol : .white)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(useMint ? MatchTheme.mint : MatchTheme.petrol, in: shape)
            .contentShape(shape)
            .opacity(!isEnabled ? 0.46 : configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

extension View {
    func matchScreen() -> some View {
        fontDesign(.rounded)
            .foregroundStyle(MatchTheme.ink)
            .tint(MatchTheme.accent)
            .background(MatchTheme.canvas.ignoresSafeArea())
    }

    func surface(corner: CGFloat = 18, border: Color? = nil) -> some View {
        let shape = RoundedRectangle(cornerRadius: corner)
        return background(MatchTheme.surface, in: shape)
            .overlay { shape.strokeBorder(border ?? MatchTheme.line, lineWidth: border == nil ? 1 : 2) }
    }

    func studyCard(stacked: Bool = false) -> some View {
        let shape = RoundedRectangle(cornerRadius: stacked ? 32 : 24)
        return foregroundStyle(.white)
            .background(
                LinearGradient(
                    colors: [Color(red: 0.01, green: 0.31, blue: 0.35), MatchTheme.petrol],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                ), in: shape
            )
            .overlay { shape.strokeBorder(MatchTheme.mint.opacity(0.16)) }
            .background {
                if stacked {
                    shape.fill(Color(red: 0.22, green: 0.78, blue: 0.68))
                        .padding(.horizontal, 13)
                        .offset(y: -10)
                        .background {
                            shape.fill(MatchTheme.mint.opacity(0.5))
                                .padding(.horizontal, 26)
                                .offset(y: -19)
                        }
                }
            }
            .shadow(color: MatchTheme.petrol.opacity(0.12), radius: 14, y: 7)
            .padding(.top, stacked ? 19 : 0)
    }

    func actionArea() -> some View {
        frame(maxWidth: 520)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity)
            .background { MatchTheme.canvas.allowsHitTesting(false) }
    }

    func secondaryAction(muted: Bool = false) -> some View {
        buttonStyle(.plain)
            .labelStyle(.titleAndIcon)
            .font(.subheadline.weight(muted ? .medium : .semibold))
            .foregroundStyle(muted ? MatchTheme.muted : MatchTheme.accent)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct MatchProgress: View {
    let count: Int
    let total: Int
    var onPetrol = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fraction = min(1, max(0, CGFloat(count) / CGFloat(max(1, total))))
        GeometryReader { proxy in
            Capsule()
                .fill(onPetrol ? Color.white.opacity(0.18) : MatchTheme.line)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(onPetrol ? MatchTheme.mint : MatchTheme.accent)
                        .frame(width: proxy.size.width * fraction)
                }
        }
        .frame(height: 8)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: fraction)
        .accessibilityHidden(true)
    }
}

struct TopicProgress: View {
    let topic: StudyTopic
    var onPetrol = false

    var body: some View {
        VStack(spacing: 10) {
            MatchProgress(count: topic.introducedWordCount, total: topic.wordCount, onPetrol: onPetrol)
            Text("\(topic.introducedWordCount) / \(topic.wordCount) kelime")
                .font(.subheadline.monospacedDigit().weight(.medium))
                .foregroundStyle(onPetrol ? Color.white.opacity(0.85) : MatchTheme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Konu ilerlemesi")
        .accessibilityValue("\(topic.introducedWordCount) / \(topic.wordCount) kelime")
    }
}

extension StudyOutcome: Identifiable {
    var id: Self { self }

    var color: Color {
        switch self {
        case .correct: MatchTheme.accent
        case .review: MatchTheme.warning
        case .wrong: MatchTheme.error
        }
    }

    var symbol: String {
        switch self {
        case .correct: "checkmark.circle.fill"
        case .review: "questionmark.circle.fill"
        case .wrong: "xmark.circle.fill"
        }
    }
}
