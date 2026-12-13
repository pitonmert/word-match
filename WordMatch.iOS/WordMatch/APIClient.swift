import Foundation

struct APIClient {
    let baseURL: URL
    var access: CloudflareAccess?

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = .shared
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.waitsForConnectivity = true
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 10
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    func sessionUser() async throws -> AuthenticatedUser? {
        do {
            let request = URLRequest(url: authURL("session"))
            return try decode(AuthenticatedUser.self, from: await send(request))
        } catch APIError.httpStatus(401) {
            removeAuthCookies()
            return nil
        }
    }

    func signIn(identifier: String, password: String) async throws -> AuthenticatedUser {
        let body = try JSONEncoder().encode(LoginRequest(identifier: identifier, password: password))
        let data = try await mutate(authURL("login"), body: body)
        return try decode(AuthenticatedUser.self, from: data)
    }

    func signOut() async {
        defer { removeAuthCookies() }
        _ = try? await mutate(authURL("logout"))
    }

    func studyOverview() async throws -> StudyOverview {
        let request = URLRequest(url: baseURL.appending(path: "api/study"))
        return try decode(StudyOverview.self, from: await send(request))
    }

    func studySession(id: UUID) async throws -> StudySession {
        let request = URLRequest(url: studySessionURL(id))
        return try decode(StudySession.self, from: await send(request))
    }

    func continueStudy() async throws -> StudySession {
        try decode(StudySession.self, from: await mutate(studySessionsURL.appending(path: "continue")))
    }

    func takeOverStudy() async throws -> StudySession {
        try decode(StudySession.self, from: await mutate(studySessionsURL.appending(path: "takeover")))
    }

    func startReview() async throws -> StudySession {
        let body = try JSONEncoder().encode(StartStudyRequest(mode: .review))
        return try decode(StudySession.self, from: await mutate(studySessionsURL, body: body))
    }

    func answer(
        sessionID: UUID,
        question: StudyQuestion,
        selectedIndex: Int? = nil,
        writtenAnswer: String? = nil
    ) async throws -> StudyAnswer {
        let body = try JSONEncoder().encode(AnswerRequest(
            position: question.position,
            wordId: question.wordId,
            selectedIndex: selectedIndex,
            writtenAnswer: writtenAnswer
        ))
        let url = studySessionURL(sessionID).appending(path: "answers")
        return try decode(StudyAnswer.self, from: await mutate(url, body: body))
    }

    func deferSkill(sessionID: UUID, dimension: StudyDimension) async throws -> StudySession {
        let body = try JSONEncoder().encode(DeferralRequest(dimension: dimension))
        let url = studySessionURL(sessionID).appending(path: "deferrals")
        return try decode(StudySession.self, from: await mutate(url, body: body))
    }

    func continueStudy(after sessionID: UUID) async throws -> StudySession {
        let url = studySessionURL(sessionID).appending(path: "continue")
        return try decode(StudySession.self, from: await mutate(url))
    }

    func releaseResults(sessionID: UUID) async throws {
        _ = try await mutate(studySessionURL(sessionID), method: "DELETE")
    }

    private func mutate(_ url: URL, method: String = "POST", body: Data? = nil) async throws -> Data {
        let tokenRequest = URLRequest(url: authURL("antiforgery"))
        let data = try await send(tokenRequest)
        let antiforgery = try decode(AntiforgeryResponse.self, from: data)

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(antiforgery.token, forHTTPHeaderField: "X-XSRF-TOKEN")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }
        return try await send(request)
    }

    private func authURL(_ action: String) -> URL {
        baseURL.appending(path: "api/auth").appending(path: action)
    }

    private var studySessionsURL: URL {
        baseURL.appending(path: "api/study-sessions")
    }

    private func studySessionURL(_ id: UUID) -> URL {
        studySessionsURL.appending(path: id.uuidString)
    }

    private func send(_ request: URLRequest) async throws -> Data {
        var request = request
        let token = try await access?.token()
        if let token {
            guard let url = request.url, CloudflareAccess.sameOrigin(url, baseURL) else {
                throw APIError.accessResponseInvalid
            }
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await Self.session.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse else {
            throw APIError.invalidResponse
        }
        if let access, let token, CloudflareAccess.isChallenge(httpResponse, resource: baseURL) {
            await access.reject(token)
            throw APIError.accessRequired
        }
        guard (200..<300).contains(httpResponse.statusCode) else {
            if httpResponse.statusCode == 400 || httpResponse.statusCode == 409,
                let problem = try? JSONDecoder().decode(StudyProblemResponse.self, from: data)
            {
                throw APIError.studyRejected(status: httpResponse.statusCode, code: problem.code, message: problem.message)
            }
            throw APIError.httpStatus(httpResponse.statusCode)
        }
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else {
            throw APIError.invalidResponse
        }
        return value
    }

    func removeAuthCookies() {
        let storage = HTTPCookieStorage.shared
        let authNames = ["WordMatch.Auth.Development", "__Host-WordMatch.Auth"]
        let antiforgeryNames = ["WordMatch.XSRF.Development", "__Host-WordMatch.XSRF"]

        for cookie in storage.cookies(for: baseURL) ?? [] {
            let isAuthCookie = authNames.contains { name in
                let chunkPrefix = name + "C"
                return cookie.name == name || (
                    cookie.name.hasPrefix(chunkPrefix)
                        && Int(cookie.name.dropFirst(chunkPrefix.count)) != nil
                )
            }
            if isAuthCookie || antiforgeryNames.contains(cookie.name) {
                storage.deleteCookie(cookie)
            }
        }
    }

    private struct LoginRequest: Encodable {
        let identifier: String
        let password: String
    }

    private struct AntiforgeryResponse: Decodable {
        let token: String
    }

    private struct StudyProblemResponse: Decodable {
        let code: String?
        let message: String?
    }

    private struct StartStudyRequest: Encodable {
        let mode: StudySession.Mode
    }

    private struct AnswerRequest: Encodable {
        let position: Int
        let wordId: Int
        let selectedIndex: Int?
        let writtenAnswer: String?
    }

    private struct DeferralRequest: Encodable {
        let dimension: StudyDimension
    }
}

struct AuthenticatedUser: Decodable, Sendable {
    let userId: String
    let email: String
    let username: String
}

enum APIError: Error {
    case invalidResponse
    case accessRequired
    case accessResponseInvalid
    case httpStatus(Int)
    case studyRejected(status: Int, code: String?, message: String?)

    var isOwnedByAnotherDevice: Bool {
        if case .studyRejected(409, "study_session_owned_by_another_device", _) = self { return true }
        return false
    }
}
