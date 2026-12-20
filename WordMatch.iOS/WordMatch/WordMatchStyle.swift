import SwiftUI

enum MatchTheme {
    static let canvas = adaptive(0xF5F5F7, 0x101012)
    static let surface = adaptive(0xFFFFFF, 0x1C1C1E)
    static let line = adaptive(0xE4E4E7, 0x38383C)
    static let ink = adaptive(0x18181B, 0xF5F5F7)
    static let muted = adaptive(0x5B5D66, 0xB4B4BD)

    static let accent = adaptive(0x097052, 0x58D6A7)
    static let onAccent = adaptive(0xFFFFFF, 0x101012)
    static let reinforcement = adaptive(0x245C9E, 0x83B8FF)
    static let success = adaptive(0x2F6B28, 0x93D780)
    static let warning = adaptive(0x925000, 0xFFB765)
    static let error = adaptive(0xB32D3E, 0xFF8794)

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
    var isBusy = false
    var isProminent = true
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let foreground = isProminent ? MatchTheme.onAccent : MatchTheme.ink
        let background = isEnabled || isBusy ? MatchTheme.accent : MatchTheme.line
        let shape = RoundedRectangle(cornerRadius: 18)
        Self.labelLayout(configuration.label)
            .foregroundStyle(isEnabled ? foreground : MatchTheme.muted)
            .opacity(isBusy ? 0 : 1)
            .background(isProminent ? background : .clear, in: shape)
            .overlay {
                if isBusy {
                    ProgressView()
                        .tint(foreground)
                        .accessibilityHidden(true)
                }
            }
            .contentShape(shape)
            .opacity(configuration.isPressed ? 0.8 : 1)
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.98 : 1)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isPressed)
    }

    static func labelLayout(_ label: some View) -> some View {
        label
            .font(.headline)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, minHeight: 56)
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

    func studyCard() -> some View {
        foregroundStyle(MatchTheme.ink)
            .surface(corner: 24)
            .shadow(color: .black.opacity(0.06), radius: 14, y: 7)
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
            .foregroundStyle(muted ? MatchTheme.muted : MatchTheme.ink)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

struct CenteredContent: Layout {
    let viewportHeight: CGFloat
    let spacing: CGFloat
    var centeringHeight: CGFloat? = nil

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? subviews.map { $0.sizeThatFits(.unspecified).width }.max() ?? 0
        let contentProposal = ProposedViewSize(width: width, height: nil)
        let mainHeight = subviews[0].sizeThatFits(contentProposal).height
        let detailHeight = subviews[1].sizeThatFits(contentProposal).height
        let detailSpace = detailHeight > 0 ? spacing + detailHeight : 0
        return CGSize(width: width, height: max(viewportHeight, topInset(for: mainHeight) + mainHeight + detailSpace))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let contentProposal = ProposedViewSize(width: bounds.width, height: nil)
        let mainHeight = subviews[0].sizeThatFits(contentProposal).height
        let mainTop = bounds.minY + topInset(for: mainHeight)
        subviews[0].place(at: CGPoint(x: bounds.midX, y: mainTop), anchor: .top, proposal: contentProposal)
        subviews[1].place(
            at: CGPoint(x: bounds.midX, y: mainTop + mainHeight + spacing), anchor: .top, proposal: contentProposal
        )
    }

    private func topInset(for mainHeight: CGFloat) -> CGFloat {
        // Keep supporting content below the centered region without shifting it.
        max(0, ((centeringHeight ?? viewportHeight) - mainHeight) / 2)
    }
}

struct MatchProgress: View {
    let count: Int
    let total: Int
    var tint: Color = MatchTheme.accent
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let fraction = min(1, max(0, CGFloat(count) / CGFloat(max(1, total))))
        GeometryReader { proxy in
            Capsule()
                .fill(MatchTheme.line)
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(tint)
                        .frame(width: proxy.size.width * fraction)
                }
        }
        .frame(height: 8)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: fraction)
        .accessibilityHidden(true)
    }
}

struct TopicProgress: View {
    let topic: StudyTopic?
    let reviewCount: Int
    let detailLines: Int

    private var detail: String {
        if let topic {
            return "\(topic.introducedWordCount) / \(topic.wordCount) kelime"
        }
        return reviewCount > 0 ? "Daha önce çalıştığın kelimeleri hatırla." : " "
    }

    var body: some View {
        VStack(spacing: 10) {
            MatchProgress(count: topic?.introducedWordCount ?? 0, total: topic?.wordCount ?? 0)
                .opacity(topic == nil ? 0 : 1)
            HStack(spacing: 6) {
                Text(detail)
                    .lineLimit(detailLines, reservesSpace: true)
                if topic?.isCompleted == true {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(MatchTheme.success)
                        .accessibilityHidden(true)
                }
            }
            .font(.subheadline.monospacedDigit().weight(.medium))
            .foregroundStyle(MatchTheme.muted)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(topic == nil ? "Pekiştirme" : "Konu ilerlemesi")
        .accessibilityValue(topic?.isCompleted == true ? "\(detail), Tamamlandı" : detail)
    }
}

extension StudyOutcome {
    var color: Color {
        switch self {
        case .correct: MatchTheme.success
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
