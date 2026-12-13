import CryptoKit
import Foundation
import Security

actor CloudflareAccess {
    static let callback = URL(string: "com.pitonmert.wordmatch:/oauth/callback")!

    private let resource: URL
    private let storage: TokenStorage
    private let session: URLSession
    private var credentials: Credentials?
    private var refreshing: Task<Credentials, Error>?

    init(resource: URL, session: URLSession? = nil) {
        self.resource = resource
        self.session = session ?? Self.directSession
        storage = TokenStorage(account: resource.absoluteString)
    }

    func token() async throws -> String {
        if credentials == nil { credentials = try storage.load() }
        guard let credentials else { throw APIError.accessRequired }
        if credentials.expiresAt.timeIntervalSinceNow > 30 {
            return credentials.accessToken
        }
        if let refreshing { return try await refreshing.value.accessToken }
        let task = Task {
            try await exchange(
                endpoint: credentials.tokenEndpoint,
                fields: [
                    "grant_type": "refresh_token",
                    "refresh_token": credentials.refreshToken,
                    "client_id": credentials.clientID,
                    "resource": resource.absoluteString
                ],
                clientID: credentials.clientID,
                previousRefreshToken: credentials.refreshToken
            )
        }
        refreshing = task
        defer { refreshing = nil }
        do {
            let updated = try await task.value
            try save(updated)
            return updated.accessToken
        } catch APIError.accessRequired {
            try storage.clear()
            self.credentials = nil
            throw APIError.accessRequired
        }
    }

    func reject(_ token: String) async {
        if let refreshing { _ = try? await refreshing.value }
        guard var credentials, credentials.accessToken == token else { return }
        credentials.expiresAt = .distantPast
        self.credentials = credentials
    }

    func signIn(openBrowser: @MainActor @Sendable (URL) async throws -> URL) async throws {
        let metadata = try await discover()
        let registration = ClientRegistration(
            redirectURIs: [Self.callback.absoluteString],
            grantTypes: ["authorization_code", "refresh_token"],
            responseTypes: ["code"],
            tokenEndpointAuthMethod: "none",
            resource: resource.absoluteString
        )
        var request = URLRequest(url: metadata.registrationEndpoint)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(registration)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let client = try await json(RegisteredClient.self, request: request)
        guard client.tokenEndpointAuthMethod == "none", !client.clientID.isEmpty else {
            throw APIError.accessResponseInvalid
        }

        let proof = try Proof()
        let fields = [
            "client_id": client.clientID,
            "redirect_uri": Self.callback.absoluteString,
            "response_type": "code",
            "code_challenge": proof.challenge,
            "code_challenge_method": "S256",
            "state": proof.state,
            "resource": resource.absoluteString
        ]
        guard let endpoint = Self.authorizationURL(metadata.authorizationEndpoint, fields: fields) else {
            throw APIError.accessResponseInvalid
        }
        let callback = try await openBrowser(endpoint)
        let code = try Self.authorizationCode(from: callback, state: proof.state)
        let updated = try await exchange(
            endpoint: metadata.tokenEndpoint,
            fields: [
                "grant_type": "authorization_code",
                "code": code,
                "redirect_uri": Self.callback.absoluteString,
                "code_verifier": proof.verifier,
                "client_id": client.clientID,
                "resource": resource.absoluteString
            ],
            clientID: client.clientID
        )
        try save(updated)
    }

    static func isChallenge(_ response: HTTPURLResponse, resource: URL) -> Bool {
        guard response.statusCode == 401,
              let header = response.value(forHTTPHeaderField: "WWW-Authenticate"),
              header.lowercased().hasPrefix("bearer "),
              let marker = header.range(of: "resource_metadata=\"", options: .caseInsensitive),
              let url = URL(string: String(header[marker.upperBound...].prefix(while: { $0 != "\"" })))
        else { return false }
        return sameOrigin(url, resource) && url.path.hasPrefix("/.well-known/")
    }

    private func discover() async throws -> ServerMetadata {
        // The resource is configured by the app. OAuth requests never follow redirects.
        let address = resource.appending(path: ".well-known/cloudflare-access-protected-resource/")
        let protected = try await json(ResourceMetadata.self, request: URLRequest(url: address))
        guard Self.sameOrigin(protected.resource, resource),
              protected.resource.path.isEmpty || protected.resource.path == "/",
              protected.resource.query == nil,
              let authority = protected.authorizationServers.first,
              let host = authority.host,
              host.hasSuffix(".cloudflareaccess.com"),
              authority.scheme == "https", authority.user == nil, authority.password == nil,
              authority.port == nil, authority.query == nil, authority.fragment == nil,
              authority.path.isEmpty || authority.path == "/"
        else { throw APIError.accessResponseInvalid }

        let discovery = authority.appending(path: ".well-known/oauth-authorization-server")
        let metadata = try await json(ServerMetadata.self, request: URLRequest(url: discovery))
        guard metadata.tokenEndpointAuthMethodsSupported.contains("none"),
              metadata.codeChallengeMethodsSupported.contains("S256"),
              [metadata.authorizationEndpoint, metadata.tokenEndpoint, metadata.registrationEndpoint]
                  .allSatisfy({ Self.sameOrigin($0, authority) })
        else { throw APIError.accessResponseInvalid }
        return metadata
    }

    private func exchange(
        endpoint: URL,
        fields: [String: String],
        clientID: String,
        previousRefreshToken: String? = nil
    ) async throws -> Credentials {
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = Data(Self.form(fields).utf8)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw APIError.accessResponseInvalid }
        if http.statusCode == 400 || http.statusCode == 401,
           (try? JSONDecoder.oauth.decode(TokenRejection.self, from: data).error) == "invalid_grant" {
            throw APIError.accessRequired
        }
        guard http.statusCode == 200,
              let token = try? JSONDecoder.oauth.decode(TokenResponse.self, from: data),
              token.tokenType.lowercased() == "bearer",
              token.expiresIn > 0, token.expiresIn.isFinite,
              !token.accessToken.isEmpty,
              let refreshToken = token.refreshToken ?? previousRefreshToken, !refreshToken.isEmpty
        else { throw APIError.accessResponseInvalid }
        return Credentials(
            clientID: clientID, tokenEndpoint: endpoint, accessToken: token.accessToken,
            refreshToken: refreshToken, expiresAt: Date().addingTimeInterval(token.expiresIn)
        )
    }

    private func json<Value: Decodable>(_ type: Value.Type, request: URLRequest) async throws -> Value {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let value = try? JSONDecoder.oauth.decode(type, from: data)
        else { throw APIError.accessResponseInvalid }
        return value
    }

    private func save(_ value: Credentials) throws {
        try storage.save(value)
        credentials = value
    }

    static func authorizationCode(from url: URL, state: String) throws -> String {
        guard let callback = URLComponents(url: url, resolvingAgainstBaseURL: false),
              callback.scheme == Self.callback.scheme, callback.host == nil,
              callback.user == nil, callback.port == nil, callback.fragment == nil,
              callback.path == Self.callback.path
        else { throw APIError.accessResponseInvalid }
        let items = callback.queryItems ?? []
        let returnedStates = items.filter { $0.name == "state" }
        guard returnedStates.count == 1, returnedStates.first?.value == state else {
            throw APIError.accessResponseInvalid
        }
        if items.contains(where: { $0.name == "error" && $0.value == "access_denied" }) {
            throw APIError.accessRequired
        }
        let codes = items.filter { $0.name == "code" }
        guard !items.contains(where: { $0.name == "error" }),
              codes.count == 1, let code = codes.first?.value, !code.isEmpty
        else { throw APIError.accessResponseInvalid }
        return code
    }

    static func sameOrigin(_ url: URL, _ reference: URL) -> Bool {
        url.scheme == "https" && reference.scheme == "https"
            && url.host != nil && url.host == reference.host
            && (url.port ?? 443) == (reference.port ?? 443)
            && url.user == nil && url.password == nil
    }

    private static func authorizationURL(_ url: URL, fields: [String: String]) -> URL? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.query == nil, components.fragment == nil
        else { return nil }
        components.percentEncodedQuery = form(fields)
        return components.url
    }

    private static func form(_ fields: [String: String]) -> String {
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { name, value in
            "\(name)=\(value.addingPercentEncoding(withAllowedCharacters: unreserved)!)"
        }.joined(separator: "&")
    }

    private static let directSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private struct Proof {
        let verifier: String
        let challenge: String
        let state: String

        init() throws {
            var verifier: String
            var challenge: String
            repeat {
                verifier = try Self.random()
                challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
            } while challenge.first == "-" || challenge.first == "_"
            self.verifier = verifier
            self.challenge = challenge
            state = try Self.random()
        }

        private static func random() throws -> String {
            var bytes = [UInt8](repeating: 0, count: 32)
            guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
                throw APIError.accessResponseInvalid
            }
            return base64URL(Data(bytes))
        }

        private static func base64URL(_ data: Data) -> String {
            data.base64EncodedString()
                .replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_")
                .replacingOccurrences(of: "=", with: "")
        }
    }

    private struct ResourceMetadata: Decodable {
        let resource: URL
        let authorizationServers: [URL]
    }

    private struct ServerMetadata: Decodable {
        let authorizationEndpoint: URL
        let tokenEndpoint: URL
        let registrationEndpoint: URL
        let tokenEndpointAuthMethodsSupported: [String]
        let codeChallengeMethodsSupported: [String]
    }

    private struct ClientRegistration: Encodable {
        let redirectURIs: [String]
        let grantTypes: [String]
        let responseTypes: [String]
        let tokenEndpointAuthMethod: String
        let resource: String

        enum CodingKeys: String, CodingKey {
            case redirectURIs = "redirect_uris"
            case grantTypes = "grant_types"
            case responseTypes = "response_types"
            case tokenEndpointAuthMethod = "token_endpoint_auth_method"
            case resource
        }
    }

    private struct RegisteredClient: Decodable {
        let clientId: String
        let tokenEndpointAuthMethod: String
        var clientID: String { clientId }
    }

    private struct TokenResponse: Decodable {
        let accessToken: String
        let refreshToken: String?
        let tokenType: String
        let expiresIn: TimeInterval
    }

    private struct TokenRejection: Decodable {
        let error: String
    }

    private struct Credentials: Codable {
        let clientID: String
        let tokenEndpoint: URL
        let accessToken: String
        let refreshToken: String
        var expiresAt: Date
    }

    private struct TokenStorage {
        let account: String

        private var query: [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: "com.pitonmert.wordmatch.cloudflare-access",
                kSecAttrAccount as String: account
            ]
        }

        func load() throws -> Credentials? {
            var lookup = query
            lookup[kSecReturnData as String] = true
            var item: CFTypeRef?
            let status = SecItemCopyMatching(lookup as CFDictionary, &item)
            if status == errSecItemNotFound { return nil }
            guard status == errSecSuccess, let data = item as? Data else {
                throw APIError.accessResponseInvalid
            }
            return try JSONDecoder().decode(Credentials.self, from: data)
        }

        func save(_ value: Credentials) throws {
            let attributes = [kSecValueData as String: try JSONEncoder().encode(value)]
            let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
            if status == errSecSuccess { return }
            guard status == errSecItemNotFound else { throw APIError.accessResponseInvalid }
            var item = query.merging(attributes) { _, new in new }
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else {
                throw APIError.accessResponseInvalid
            }
        }

        func clear() throws {
            let status = SecItemDelete(query as CFDictionary)
            guard status == errSecSuccess || status == errSecItemNotFound else {
                throw APIError.accessResponseInvalid
            }
        }
    }
}

private extension JSONDecoder {
    static var oauth: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }
}

final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? {
        nil
    }
}
