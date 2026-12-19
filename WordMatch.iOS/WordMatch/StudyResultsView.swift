import SwiftUI

struct StudyResultsView: View {
    let session: StudySession

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark")
                .font(.system(size: 32, weight: .heavy, design: .rounded))
                .foregroundStyle(MatchTheme.accent)
                .frame(width: 76, height: 76)
                .background(MatchTheme.accent.opacity(0.1), in: Circle())
                .padding(7)
                .accessibilityHidden(true)
            Text("Oturum tamamlandı")
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
            Text(session.mode == .review ? "Pekiştirme çalışması" : session.title)
                .foregroundStyle(MatchTheme.muted)
        }
        .multilineTextAlignment(.center)
    }
}
