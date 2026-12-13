import Foundation

struct APIConfiguration {
    let baseURL: URL?
    let usesCloudflareAccess: Bool

    init(bundle: Bundle) {
        let environment = bundle.object(forInfoDictionaryKey: "WordMatchAPIEnvironment") as? String
        usesCloudflareAccess = environment == "Production"
        if let address = bundle.object(forInfoDictionaryKey: "WordMatchAPIBaseURL") as? String,
            let url = URL(string: address),
            let host = url.host, !host.isEmpty,
            url.scheme == "https" || (environment == "Development" && url.scheme == "http")
        {
            baseURL = url
        } else {
            baseURL = nil
        }
    }
}
