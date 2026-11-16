import CryptoKit
import Foundation

public enum PersonalNotificationSource: String, Sendable {
    case codex
    case claudeCode
    case antigravity

    var displayName: String {
        switch self {
        case .codex:
            return "Codex"
        case .claudeCode:
            return "Claude Code"
        case .antigravity:
            return "Antigravity"
        }
    }

    // Each host keeps its own attempt namespace so identically named rounds
    // from different hosts can never claim one another's marker. The Codex
    // value is frozen; changing it would orphan existing markers.
    var attemptDomain: String {
        switch self {
        case .codex:
            return "codex-personal-round-v1"
        case .claudeCode:
            return "claude-code-personal-round-v1"
        case .antigravity:
            return "antigravity-personal-round-v1"
        }
    }
}

public struct PersonalNotificationAction: Equatable, Sendable {
    public let source: PersonalNotificationSource
    public let attemptKey: String
    public let projectName: String
    public let message: String
    public let observedAt: Date

    public init(
        source: PersonalNotificationSource,
        attemptKey: String,
        projectName: String,
        message: String,
        observedAt: Date
    ) {
        self.source = source
        self.attemptKey = attemptKey
        self.projectName = projectName
        self.message = message
        self.observedAt = observedAt
    }
}

public struct PersonalNotifier: Sendable {
    public static let maximumInputBytes = 256 * 1_024
    public static let fallbackProjectName = "无本地项目"

    public static let maximumDeviceLabelBytes = 64

    private static let maximumIdentityBytes = 1_024
    private static let maximumProjectCharacters = 80
    private static let maximumDeviceLabelCharacters = 24

    public init() {}

    public func makeAction(
        from input: Data,
        deviceLabel: String? = nil,
        observedAt: Date = Date(),
        timeZone: TimeZone = .current
    ) -> PersonalNotificationAction? {
        guard !input.isEmpty, input.count <= Self.maximumInputBytes else {
            return nil
        }

        guard let hookInput = try? JSONDecoder().decode(StopHookInput.self, from: input),
              hookInput.hookEventName == "Stop",
              hookInput.stopHookActive != true,
              Self.isValidIdentity(hookInput.sessionID),
              let round = Self.round(from: hookInput) else {
            return nil
        }

        let projectName = Self.safeProjectName(from: hookInput.cwd)
        let attemptKey = Self.attemptKey(
            source: round.source,
            sessionID: hookInput.sessionID,
            roundID: round.identifier
        )
        let timestamp = Self.timestamp(observedAt, timeZone: timeZone)
        // An unset or unsafe label degrades to the host name alone rather than
        // sending anything the user did not explicitly choose.
        let origin = [round.source.displayName, Self.safeDeviceLabel(deviceLabel)]
            .compactMap { $0 }
            .joined(separator: " ")
        let message = """
        \(origin) 本轮已结束

        项目：\(projectName)
        时间：\(timestamp)
        """

        return PersonalNotificationAction(
            source: round.source,
            attemptKey: attemptKey,
            projectName: projectName,
            message: message,
            observedAt: observedAt
        )
    }

    // Codex identifies a round with turn_id, Claude Code with prompt_id.
    // Exactly one host field is expected; a present but invalid one is a
    // malformed round rather than a reason to fall through to the other host.
    private static func round(
        from hookInput: StopHookInput
    ) -> (source: PersonalNotificationSource, identifier: String)? {
        if let turnID = hookInput.turnID {
            return isValidIdentity(turnID) ? (.codex, turnID) : nil
        }
        if let promptID = hookInput.promptID {
            return isValidIdentity(promptID) ? (.claudeCode, promptID) : nil
        }
        return nil
    }

    static func isValidIdentity(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.count <= maximumIdentityBytes,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }

        let disallowed = CharacterSet.controlCharacters.union(.newlines)
        return !value.unicodeScalars.contains { disallowed.contains($0) }
    }

    static func safeProjectName(from cwd: String?) -> String {
        guard let cwd,
              let component = cwd.split(separator: "/", omittingEmptySubsequences: true).last else {
            return fallbackProjectName
        }

        let candidate = String(component)
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let disallowed = CharacterSet.controlCharacters.union(.newlines)

        guard !trimmed.isEmpty,
              trimmed != ".",
              trimmed != "..",
              trimmed.count <= maximumProjectCharacters,
              !trimmed.unicodeScalars.contains(where: { disallowed.contains($0) }) else {
            return fallbackProjectName
        }

        return trimmed
    }

    // The device label is chosen by the user at install time, never derived
    // from the machine name: macOS defaults that name to "<real name>'s Mac",
    // which must not reach Telegram.
    static func safeDeviceLabel(_ candidate: String?) -> String? {
        guard let candidate,
              candidate.utf8.count <= maximumDeviceLabelBytes else {
            return nil
        }

        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        let disallowed = CharacterSet.controlCharacters.union(.newlines)

        guard !trimmed.isEmpty,
              trimmed.count <= maximumDeviceLabelCharacters,
              !trimmed.unicodeScalars.contains(where: { disallowed.contains($0) }) else {
            return nil
        }

        return trimmed
    }

    private static func attemptKey(
        source: PersonalNotificationSource,
        sessionID: String,
        roundID: String
    ) -> String {
        sha256Hex(domain: source.attemptDomain, components: [sessionID, roundID])
    }

    static func sha256Hex(domain: String, components: [String]) -> String {
        var material = Data(domain.utf8)
        for component in components {
            appendLengthSeparated(component, to: &material)
        }

        return SHA256.hash(data: material)
            .map { String(format: "%02x", $0) }
            .joined()
    }

    private static func appendLengthSeparated(_ value: String, to data: inout Data) {
        let bytes = Data(value.utf8)
        var length = UInt64(bytes.count).bigEndian
        withUnsafeBytes(of: &length) {
            data.append(contentsOf: $0)
        }
        data.append(bytes)
    }

    static func timestamp(_ date: Date, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }
}

public struct PersonalCredentials: Equatable, Sendable {
    public let botToken: String
    public let chatTarget: String

    public init(botToken: String, chatTarget: String) {
        self.botToken = botToken
        self.chatTarget = chatTarget
    }

    public var isValidForTelegram: Bool {
        Self.isValidBotToken(botToken) && Self.isValidChatTarget(chatTarget)
    }

    static func isValidBotToken(_ value: String) -> Bool {
        guard value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              value.utf8.count >= 8,
              value.utf8.count <= 256 else {
            return false
        }

        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              !parts[0].isEmpty,
              !parts[1].isEmpty,
              parts[0].utf8.allSatisfy({ (48...57).contains($0) }) else {
            return false
        }

        return parts[1].utf8.allSatisfy {
            (48...57).contains($0)
                || (65...90).contains($0)
                || (97...122).contains($0)
                || $0 == 95
                || $0 == 45
        }
    }

    static func isValidChatTarget(_ value: String) -> Bool {
        guard value == value.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty,
              value.utf8.count <= 128 else {
            return false
        }

        let disallowed = CharacterSet.whitespacesAndNewlines.union(.controlCharacters)
        return !value.unicodeScalars.contains {
            disallowed.contains($0)
        }
    }
}

public protocol PersonalCredentialSource: Sendable {
    func loadCredentials() -> PersonalCredentials?
}

public enum PersonalDeliveryResponse: Equatable, Sendable {
    case accepted
    case rejected
    case timedOut
    case resultUnknown
}

public protocol PersonalDeliveryClient: Sendable {
    func send(
        message: String,
        credentials: PersonalCredentials
    ) -> PersonalDeliveryResponse
}

public enum PersonalAttemptResult: Equatable, Sendable {
    case claimedButNotConfigured
    case accepted
    case rejected
    case resultUnknown
    case duplicate
}

public struct PersonalNotificationRunner: Sendable {
    private let ledger: PersonalAttemptLedger
    private let credentialSource: any PersonalCredentialSource
    private let deliveryClient: any PersonalDeliveryClient

    public init(
        ledger: PersonalAttemptLedger,
        credentialSource: any PersonalCredentialSource,
        deliveryClient: any PersonalDeliveryClient
    ) {
        self.ledger = ledger
        self.credentialSource = credentialSource
        self.deliveryClient = deliveryClient
    }

    public func run(_ action: PersonalNotificationAction) throws -> PersonalAttemptResult {
        guard try ledger.claim(action) else {
            return .duplicate
        }

        guard let credentials = credentialSource.loadCredentials() else {
            return .claimedButNotConfigured
        }

        switch deliveryClient.send(message: action.message, credentials: credentials) {
        case .accepted:
            return .accepted
        case .rejected:
            return .rejected
        case .timedOut, .resultUnknown:
            return .resultUnknown
        }
    }
}

private struct StopHookInput: Decodable {
    let sessionID: String
    let turnID: String?
    let promptID: String?
    let cwd: String?
    let hookEventName: String
    // Absent means "not a continuation": a host that stops publishing this
    // field must not silently disable delivery.
    let stopHookActive: Bool?

    enum CodingKeys: String, CodingKey {
        case sessionID = "session_id"
        case turnID = "turn_id"
        case promptID = "prompt_id"
        case cwd
        case hookEventName = "hook_event_name"
        case stopHookActive = "stop_hook_active"
    }
}
