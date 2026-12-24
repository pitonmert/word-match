import Foundation

@MainActor
final class APIClient {
    let baseURL: URL
    let access: CloudflareAccess?

    private var authenticationGeneration = UUID()
    private var antiforgeryRequest: (id: UUID, task: Task<String, Error>)?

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

    init(baseURL: URL, access: CloudflareAccess?) {
        self.baseURL = baseURL
        self.access = access
    }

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
        invalidateAuthentication()
        let body = try JSONEncoder().encode(LoginRequest(identifier: identifier, password: password))
        let data = try await mutate(authURL("login"), body: body, cacheAntiforgeryToken: false)
        return try decode(AuthenticatedUser.self, from: data)
    }

    func register(email: String, username: String, password: String) async throws -> AuthenticatedUser {
        invalidateAuthentication()
        let body = try JSONEncoder().encode(RegisterRequest(email: email, username: username, password: password))
        let data = try await mutate(authURL("register"), body: body, cacheAntiforgeryToken: false)
        return try decode(AuthenticatedUser.self, from: data)
    }

    func signOut() async {
        invalidateAuthentication()
        defer { removeAuthCookies() }
        _ = try? await mutate(authURL("logout"), cacheAntiforgeryToken: false)
    }

    func words() async throws -> [CatalogWord] {
        let request = URLRequest(url: baseURL.appending(path: "api/words"))
        return try decode([CatalogWord].self, from: await send(request))
    }

    func studyOverview() async throws -> StudyOverview {
        let request = URLRequest(url: baseURL.appending(path: "api/study").appending(queryItems: [
            URLQueryItem(name: "endOfSessionRetry", value: "1"),
            URLQueryItem(name: "separateReview", value: "1"),
            URLQueryItem(name: "reviewQueue", value: "1"),
            URLQueryItem(name: "answeredHome", value: "1"),
        ]))
        return try decode(StudyOverview.self, from: await send(request))
    }

    func studySession(id: UUID) async throws -> StudySession {
        let request = URLRequest(url: questionPackageURL(studySessionURL(id)))
        return try decode(StudySession.self, from: await send(request))
    }

    func continueStudy() async throws -> StudySession {
        try decode(StudySession.self, from: await mutate(questionPackageURL(studySessionsURL.appending(path: "continue"))))
    }

    func takeOverStudy() async throws -> StudySession {
        try decode(StudySession.self, from: await mutate(questionPackageURL(studySessionsURL.appending(path: "takeover"))))
    }

    func startTopic(id: Int, replacing: Bool) async throws -> StudySession {
        let request = StartStudyRequest(mode: .topic, curriculumTopicId: id, replaceActiveSession: replacing)
        let body = try JSONEncoder().encode(request)
        return try decode(StudySession.self, from: await mutate(questionPackageURL(studySessionsURL), body: body))
    }

    func startReview() async throws -> StudySession {
        let body = try JSONEncoder().encode(StartStudyRequest(mode: .review))
        let url = questionPackageURL(studySessionsURL).appending(queryItems: [
            URLQueryItem(name: "reviewBatchId", value: UUID().uuidString),
        ])
        do {
            return try decode(StudySession.self, from: await mutate(url, body: body))
        } catch {
            switch error {
            case is URLError, APIError.httpStatus(500...599):
                try Task.checkCancellation()
                return try decode(StudySession.self, from: await mutate(url, body: body))
            default:
                throw error
            }
        }
    }

    func answer(
        sessionID: UUID,
        question: StudyQuestion,
        selectedIndex: Int? = nil,
        writtenAnswer: String? = nil,
        expectedRevision: String? = nil,
        includesRetryPackage: Bool = false
    ) async throws -> StudyAnswer {
        let body = try JSONEncoder().encode(AnswerRequest(
            position: question.position,
            wordId: question.wordId,
            selectedIndex: selectedIndex,
            writtenAnswer: writtenAnswer,
            expectedRevision: expectedRevision
        ))
        let url = studySessionURL(sessionID).appending(path: "answers")
        return try decode(StudyAnswer.self, from: await mutate(
            studyFlowURL(url, includesPackage: includesRetryPackage), body: body
        ))
    }

    func deferSkill(sessionID: UUID, dimension: StudyDimension) async throws -> StudySession {
        let body = try JSONEncoder().encode(DeferralRequest(dimension: dimension))
        let url = questionPackageURL(studySessionURL(sessionID).appending(path: "deferrals"))
        return try decode(StudySession.self, from: await mutate(url, body: body))
    }

    func reportQuestion(_ report: StudyQuestionReport) async throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let url = studySessionURL(report.sessionId).appending(path: "reports")
        _ = try await mutate(url, body: encoder.encode(report))
    }

    func continueStudy(after sessionID: UUID) async throws -> StudySession {
        let url = questionPackageURL(studySessionURL(sessionID).appending(path: "continue"))
            .appending(queryItems: [URLQueryItem(name: "nextMode", value: "Topic")])
        return try decode(StudySession.self, from: await mutate(url))
    }

    func releaseResults(sessionID: UUID) async throws {
        _ = try await mutate(studySessionURL(sessionID), method: "DELETE")
    }

    private func mutate(
        _ url: URL,
        method: String = "POST",
        body: Data? = nil,
        cacheAntiforgeryToken: Bool = true
    ) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = body
        }

        guard cacheAntiforgeryToken else {
            request.setValue(try await fetchAntiforgeryToken(), forHTTPHeaderField: "X-XSRF-TOKEN")
            return try await send(request)
        }

        let generation = authenticationGeneration
        var canRefresh = true
        while true {
            let (id, token) = try await cachedAntiforgeryToken()
            request.setValue(token, forHTTPHeaderField: "X-XSRF-TOKEN")
            do {
                return try await send(request)
            } catch let error as APIError where error.isAntiforgeryRejected {
                // The server rejects this before executing the mutation.
                if antiforgeryRequest?.id == id { clearAntiforgeryToken() }
                guard canRefresh, authenticationGeneration == generation else { throw error }
                canRefresh = false
            }
        }
    }

    private func cachedAntiforgeryToken() async throws -> (id: UUID, token: String) {
        let entry = antiforgeryRequest ?? (id: UUID(), task: Task { try await fetchAntiforgeryToken() })
        antiforgeryRequest = entry
        let token: String
        do {
            token = try await entry.task.value
        } catch {
            if antiforgeryRequest?.id == entry.id { clearAntiforgeryToken() }
            throw error
        }
        try Task.checkCancellation()
        guard antiforgeryRequest?.id == entry.id else { throw CancellationError() }
        return (entry.id, token)
    }

    private func fetchAntiforgeryToken() async throws -> String {
        let request = URLRequest(url: authURL("antiforgery"))
        return try decode(AntiforgeryResponse.self, from: await send(request)).token
    }

    private func clearAntiforgeryToken() {
        antiforgeryRequest?.task.cancel()
        antiforgeryRequest = nil
    }

    private func invalidateAuthentication() {
        authenticationGeneration = UUID()
        clearAntiforgeryToken()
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

    private func questionPackageURL(_ url: URL) -> URL {
        studyFlowURL(url, includesPackage: true)
    }

    private func studyFlowURL(_ url: URL, includesPackage: Bool) -> URL {
        url.appending(queryItems: (includesPackage ? [URLQueryItem(name: "questionPackage", value: "1")] : []) + [
            URLQueryItem(name: "endOfSessionRetry", value: "1"),
            URLQueryItem(name: "separateReview", value: "1"),
            URLQueryItem(name: "reviewQueue", value: "1"),
        ])
    }

    private func send(_ request: URLRequest) async throws -> Data {
        let generation = authenticationGeneration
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
            if httpResponse.statusCode == 401, authenticationGeneration == generation {
                invalidateAuthentication()
            }
            if httpResponse.statusCode == 400, request.url?.path == authURL("register").path,
               let problem = try? JSONDecoder().decode(ValidationProblemResponse.self, from: data),
               let message = problem.firstMessage {
                throw APIError.validation(message)
            }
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
        invalidateAuthentication()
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

    private struct RegisterRequest: Encodable {
        let email: String
        let username: String
        let password: String
    }

    private struct ValidationProblemResponse: Decodable {
        let errors: [String: [String]]

        var firstMessage: String? {
            let fields = ["email", "username", "password"]
            return (fields + errors.keys.sorted())
                .compactMap { errors[$0]?.first }
                .first
        }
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
        var curriculumTopicId: Int?
        var replaceActiveSession = false
    }

    private struct AnswerRequest: Encodable {
        let position: Int
        let wordId: Int
        let selectedIndex: Int?
        let writtenAnswer: String?
        let expectedRevision: String?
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
    case validation(String)
    case accessRequired
    case accessResponseInvalid
    case httpStatus(Int)
    case studyRejected(status: Int, code: String?, message: String?)

    var isOwnedByAnotherDevice: Bool {
        if case .studyRejected(409, "study_session_owned_by_another_device", _) = self { return true }
        return false
    }

    fileprivate var isAntiforgeryRejected: Bool {
        if case .studyRejected(400, nil, "İstek doğrulama anahtarı eksik veya geçersiz.") = self { return true }
        return false
    }
}
