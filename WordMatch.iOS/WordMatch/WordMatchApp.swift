import SwiftUI

@main
struct WordMatchApp: App {
    private let client: APIClient?

    init() {
        let api = APIConfiguration(bundle: .main)
        client = api.baseURL.map { url in
            APIClient(baseURL: url, access: api.usesCloudflareAccess ? CloudflareAccess(resource: url) : nil)
        }
    }

    var body: some Scene {
        WindowGroup {
            ZStack {
                MatchTheme.canvas.ignoresSafeArea()
                if let client {
                    AuthView(client: client)
                } else {
                    ContentUnavailableView("API adresi yapılandırılmadı.", systemImage: "network.slash")
                }
            }
            .tint(MatchTheme.accent)
        }
    }
}
