import Foundation

public final class PersonalTelegramClient: PersonalDeliveryClient, @unchecked Sendable {
    public static let wallClockLimit: TimeInterval = 1.5
    public static let maximumResponseBytes = 64 * 1_024

    private let protocolClasses: [AnyClass]?
    private let timeout: TimeInterval

    public init() {
        protocolClasses = nil
        timeout = Self.wallClockLimit
    }

    init(
        protocolClasses: [AnyClass],
        timeout: TimeInterval = PersonalTelegramClient.wallClockLimit
    ) {
        self.protocolClasses = protocolClasses
        self.timeout = timeout
    }

    public func send(
        message: String,
        credentials: PersonalCredentials
    ) -> PersonalDeliveryResponse {
        guard credentials.isValidForTelegram,
              !message.isEmpty,
              let request = Self.makeRequest(
                message: message,
                credentials: credentials,
                timeout: timeout
              ) else {
            return .resultUnknown
        }

        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        if let protocolClasses {
            configuration.protocolClasses = protocolClasses
        }

        let redirectBlocker = RedirectBlocker()
        let session = URLSession(
            configuration: configuration,
            delegate: redirectBlocker,
            delegateQueue: nil
        )
        let completion = DeliveryCompletion()
        let signal = DispatchSemaphore(value: 0)
        let task = session.dataTask(with: request) { data, response, error in
            let outcome = Self.classify(
                data: data,
                response: response,
                error: error,
                encounteredRedirect: redirectBlocker.encounteredRedirect
            )
            completion.store(outcome)
            signal.signal()
        }

        task.resume()

        guard signal.wait(timeout: .now() + timeout) == .success else {
            task.cancel()
            session.invalidateAndCancel()
            return .resultUnknown
        }

        session.finishTasksAndInvalidate()
        return completion.value ?? .resultUnknown
    }

    private static func makeRequest(
        message: String,
        credentials: PersonalCredentials,
        timeout: TimeInterval
    ) -> URLRequest? {
        guard let url = URL(
            string: "https://api.telegram.org/bot\(credentials.botToken)/sendMessage"
        ) else {
            return nil
        }

        let body: [String: String] = [
            "chat_id": credentials.chatTarget,
            "text": message
        ]
        guard JSONSerialization.isValidJSONObject(body),
              let bodyData = try? JSONSerialization.data(
                withJSONObject: body,
                options: [.sortedKeys]
              ) else {
            return nil
        }

        var request = URLRequest(
            url: url,
            cachePolicy: .reloadIgnoringLocalCacheData,
            timeoutInterval: timeout
        )
        request.httpMethod = "POST"
        request.httpBody = bodyData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return request
    }

    private static func classify(
        data: Data?,
        response: URLResponse?,
        error: Error?,
        encounteredRedirect: Bool
    ) -> PersonalDeliveryResponse {
        guard error == nil,
              !encounteredRedirect,
              let httpResponse = response as? HTTPURLResponse,
              !(300..<400).contains(httpResponse.statusCode),
              let data,
              data.count <= maximumResponseBytes,
              let telegramResponse = try? JSONDecoder().decode(
                TelegramResponse.self,
                from: data
              ) else {
            return .resultUnknown
        }

        if (200..<300).contains(httpResponse.statusCode),
           telegramResponse.ok {
            return .accepted
        }

        if !telegramResponse.ok {
            return .rejected
        }

        return .resultUnknown
    }
}

private struct TelegramResponse: Decodable {
    let ok: Bool
}

private final class RedirectBlocker: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var sawRedirect = false

    var encounteredRedirect: Bool {
        lock.withLock { sawRedirect }
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        lock.withLock {
            sawRedirect = true
        }
        completionHandler(nil)
    }
}

private final class DeliveryCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: PersonalDeliveryResponse?

    var value: PersonalDeliveryResponse? {
        lock.withLock { storedValue }
    }

    func store(_ value: PersonalDeliveryResponse) {
        lock.withLock {
            guard storedValue == nil else {
                return
            }
            storedValue = value
        }
    }
}
