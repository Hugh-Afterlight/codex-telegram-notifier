import Foundation
@testable import TaskMonitorCore
import Testing

@Suite("Personal Telegram client", .serialized)
struct PersonalTelegramClientTests {
    private let credentials = PersonalCredentials(
        botToken: [
            "123456789",
            ":",
            "fictional_Telegram-token_1234567890"
        ].joined(),
        chatTarget: ["-", "100", "1234567890"].joined()
    )
    private let message = """
    Codex 本轮已结束

    项目：Fictional Project
    时间：2026-07-23 12:34:56
    """

    @Test("A successful Telegram response is accepted with one safe POST")
    func accepted() throws {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.complete(
                request: request,
                statusCode: 200,
                body: Data(#"{"ok":true}"#.utf8)
            )
        }

        let result = makeClient().send(
            message: message,
            credentials: credentials
        )

        #expect(result == .accepted)
        #expect(observation.count == 1)
        let request = try #require(observation.request)
        #expect(request.httpMethod == "POST")
        #expect(request.url?.scheme == "https")
        #expect(request.url?.host == "api.telegram.org")
        #expect(request.url?.lastPathComponent == "sendMessage")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")

        let body = try #require(observation.body)
        let object = try #require(
            JSONSerialization.jsonObject(with: body) as? [String: String]
        )
        #expect(Set(object.keys) == ["chat_id", "text"])
        #expect(object["chat_id"] == credentials.chatTarget)
        #expect(object["text"] == message)
        #expect(object["parse_mode"] == nil)
    }

    @Test("An explicit Telegram rejection is rejected without retry")
    func rejected() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.complete(
                request: request,
                statusCode: 400,
                body: Data(
                    #"{"ok":false,"description":"fictional rejection"}"#.utf8
                )
            )
        }

        let result = makeClient().send(
            message: message,
            credentials: credentials
        )

        #expect(result == .rejected)
        #expect(observation.count == 1)
    }

    @Test("A wall-clock timeout is unknown and is not retried")
    func timedOut() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, _ in
            observation.record(request)
        }

        let result = makeClient(timeout: 0.05).send(
            message: message,
            credentials: credentials
        )

        #expect(result == .resultUnknown)
        #expect(observation.count == 1)
    }

    @Test("A lost connection is unknown and is not retried")
    func connectionLost() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.fail(with: URLError(.networkConnectionLost))
        }

        let result = makeClient().send(
            message: message,
            credentials: credentials
        )

        #expect(result == .resultUnknown)
        #expect(observation.count == 1)
    }

    @Test("A malformed Telegram response is unknown")
    func malformedResponse() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.complete(
                request: request,
                statusCode: 200,
                body: Data("not-json".utf8)
            )
        }

        let result = makeClient().send(
            message: message,
            credentials: credentials
        )

        #expect(result == .resultUnknown)
        #expect(observation.count == 1)
    }

    @Test("A response larger than 64 KiB is unknown")
    func oversizedResponse() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.complete(
                request: request,
                statusCode: 200,
                body: Data(
                    repeating: 0x20,
                    count: PersonalTelegramClient.maximumResponseBytes + 1
                )
            )
        }

        let result = makeClient().send(
            message: message,
            credentials: credentials
        )

        #expect(result == .resultUnknown)
        #expect(observation.count == 1)
    }

    @Test("A redirect response is unknown and is not followed")
    func redirect() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.redirect(
                request: request,
                to: URL(string: "https://example.invalid/redirected")!
            )
        }

        let result = makeClient().send(
            message: message,
            credentials: credentials
        )

        #expect(result == .resultUnknown)
        #expect(observation.count == 1)
    }

    @Test("Invalid credentials never start a request")
    func invalidCredentials() {
        let observation = RequestObservation()
        PersonalTelegramURLProtocol.install { request, protocolInstance in
            observation.record(request)
            protocolInstance.fail(with: URLError(.badURL))
        }

        let result = makeClient().send(
            message: message,
            credentials: PersonalCredentials(
                botToken: "not-a-token",
                chatTarget: credentials.chatTarget
            )
        )

        #expect(result == .resultUnknown)
        #expect(observation.count == 0)
    }

    private func makeClient(
        timeout: TimeInterval = PersonalTelegramClient.wallClockLimit
    ) -> PersonalTelegramClient {
        PersonalTelegramClient(
            protocolClasses: [PersonalTelegramURLProtocol.self],
            timeout: timeout
        )
    }
}

private final class RequestObservation: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var requestBody: Data?

    var count: Int {
        lock.withLock { requests.count }
    }

    var request: URLRequest? {
        lock.withLock { requests.first }
    }

    var body: Data? {
        lock.withLock { requestBody }
    }

    func record(_ request: URLRequest) {
        let body = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        lock.withLock {
            requests.append(request)
            requestBody = body
        }
    }

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else {
            return nil
        }

        stream.open()
        defer { stream.close() }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4_096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            guard count >= 0 else {
                return nil
            }
            if count == 0 {
                break
            }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class PersonalTelegramURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest, PersonalTelegramURLProtocol) -> Void

    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: Handler?

    static func install(_ handler: @escaping Handler) {
        lock.withLock {
            Self.handler = handler
        }
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let currentHandler = Self.lock.withLock { Self.handler }
        guard let currentHandler else {
            fail(with: URLError(.unknown))
            return
        }
        currentHandler(request, self)
    }

    override func stopLoading() {}

    func complete(
        request: URLRequest,
        statusCode: Int,
        headers: [String: String] = [:],
        body: Data
    ) {
        guard let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: headers
        ) else {
            fail(with: URLError(.cannotParseResponse))
            return
        }

        client?.urlProtocol(
            self,
            didReceive: response,
            cacheStoragePolicy: .notAllowed
        )
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    func fail(with error: Error) {
        client?.urlProtocol(self, didFailWithError: error)
    }

    func redirect(request: URLRequest, to destination: URL) {
        guard let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 302,
            httpVersion: "HTTP/1.1",
            headerFields: ["Location": destination.absoluteString]
        ) else {
            fail(with: URLError(.cannotParseResponse))
            return
        }

        var redirectedRequest = URLRequest(url: destination)
        redirectedRequest.httpMethod = "POST"
        client?.urlProtocol(
            self,
            wasRedirectedTo: redirectedRequest,
            redirectResponse: response
        )
    }
}
