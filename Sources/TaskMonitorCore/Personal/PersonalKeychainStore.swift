import Foundation
import Security

public enum PersonalCredentialKind: String, CaseIterable, Sendable {
    case botToken = "bot-token"
    case chatTarget = "chat-target"

    fileprivate var account: String {
        switch self {
        case .botToken:
            return "telegram-bot-token"
        case .chatTarget:
            return "telegram-chat-target"
        }
    }
}

public enum PersonalCredentialStoreResult: Equatable, Sendable {
    case stored
    case invalid
    case unavailable
}

public enum PersonalCredentialConfigurationStatus: String, Equatable, Sendable {
    case configured
    case missing
    case unavailable
}

public enum PersonalCredentialDeletionResult: Equatable, Sendable {
    case deleted
    case unavailable
}

public struct PersonalKeychainStore: PersonalCredentialSource, Sendable {
    public static let service = "com.hugh.codex-telegram-notifier.v0-personal"
    public static let maximumCredentialBytes = 512

    public let service: String
    private let backend: any PersonalKeychainBackend

    public init(service: String = PersonalKeychainStore.service) {
        self.service = service
        backend = SystemPersonalKeychainBackend()
    }

    init(
        service: String = PersonalKeychainStore.service,
        backend: any PersonalKeychainBackend
    ) {
        self.service = service
        self.backend = backend
    }

    public func loadCredentials() -> PersonalCredentials? {
        guard case let .value(botToken) = read(.botToken),
              case let .value(chatTarget) = read(.chatTarget) else {
            return nil
        }

        let credentials = PersonalCredentials(
            botToken: botToken,
            chatTarget: chatTarget
        )
        return credentials.isValidForTelegram ? credentials : nil
    }

    public func store(
        _ value: String,
        for kind: PersonalCredentialKind
    ) -> PersonalCredentialStoreResult {
        guard Self.isValidStoredValue(value),
              Self.isValid(value, for: kind) else {
            return .invalid
        }

        let result = backend.store(
            data: Data(value.utf8),
            service: service,
            account: kind.account
        )
        return result == .stored ? .stored : .unavailable
    }

    public func configurationStatus() -> PersonalCredentialConfigurationStatus {
        let botToken = read(.botToken)
        let chatTarget = read(.chatTarget)
        let results = [botToken, chatTarget]

        if results.contains(where: { $0 == .unavailable }) {
            return .unavailable
        }
        if results.contains(where: { $0 == .missing }) {
            return .missing
        }
        guard case let .value(botTokenValue) = botToken,
              case let .value(chatTargetValue) = chatTarget,
              PersonalCredentials(
                botToken: botTokenValue,
                chatTarget: chatTargetValue
              ).isValidForTelegram else {
            return .unavailable
        }
        return .configured
    }

    public func deleteCredentials() -> PersonalCredentialDeletionResult {
        var unavailable = false

        for kind in PersonalCredentialKind.allCases {
            if backend.delete(
                service: service,
                account: kind.account
            ) == .unavailable {
                unavailable = true
            }
        }
        return unavailable ? .unavailable : .deleted
    }

    private func read(_ kind: PersonalCredentialKind) -> PersonalKeychainReadResult {
        switch backend.read(
            service: service,
            account: kind.account,
            failIfAuthenticationRequired: true
        ) {
        case let .data(data):
            guard data.count <= Self.maximumCredentialBytes,
                  let value = String(data: data, encoding: .utf8),
                  Self.isValidStoredValue(value) else {
                return .unavailable
            }
            return .value(value)
        case .missing:
            return .missing
        case .unavailable:
            return .unavailable
        }
    }

    private static func isValidStoredValue(_ value: String) -> Bool {
        guard !value.isEmpty,
              value.utf8.count <= maximumCredentialBytes,
              value == value.trimmingCharacters(in: .whitespacesAndNewlines) else {
            return false
        }

        return !value.unicodeScalars.contains {
            CharacterSet.whitespacesAndNewlines
                .union(.controlCharacters)
                .contains($0)
        }
    }

    private static func isValid(
        _ value: String,
        for kind: PersonalCredentialKind
    ) -> Bool {
        switch kind {
        case .botToken:
            return PersonalCredentials.isValidBotToken(value)
        case .chatTarget:
            return PersonalCredentials.isValidChatTarget(value)
        }
    }
}

private enum PersonalKeychainReadResult: Equatable {
    case value(String)
    case missing
    case unavailable
}

enum PersonalKeychainBackendReadResult: Equatable, Sendable {
    case data(Data)
    case missing
    case unavailable
}

enum PersonalKeychainBackendStoreResult: Equatable, Sendable {
    case stored
    case unavailable
}

enum PersonalKeychainBackendDeleteResult: Equatable, Sendable {
    case deletedOrMissing
    case unavailable
}

protocol PersonalKeychainBackend: Sendable {
    func read(
        service: String,
        account: String,
        failIfAuthenticationRequired: Bool
    ) -> PersonalKeychainBackendReadResult

    func store(
        data: Data,
        service: String,
        account: String
    ) -> PersonalKeychainBackendStoreResult

    func delete(
        service: String,
        account: String
    ) -> PersonalKeychainBackendDeleteResult
}

private struct SystemPersonalKeychainBackend: PersonalKeychainBackend {
    func read(
        service: String,
        account: String,
        failIfAuthenticationRequired: Bool
    ) -> PersonalKeychainBackendReadResult {
        var query = baseQuery(service: service, account: account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        if failIfAuthenticationRequired {
            query[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
        }

        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)

        switch status {
        case errSecSuccess:
            guard let data = item as? Data else {
                return .unavailable
            }
            return .data(data)
        case errSecItemNotFound:
            return .missing
        default:
            return .unavailable
        }
    }

    func store(
        data: Data,
        service: String,
        account: String
    ) -> PersonalKeychainBackendStoreResult {
        let query = baseQuery(service: service, account: account)
        let update: [CFString: Any] = [
            kSecValueData: data
        ]

        let updateStatus = SecItemUpdate(
            query as CFDictionary,
            update as CFDictionary
        )
        if updateStatus == errSecSuccess {
            return .stored
        }
        guard updateStatus == errSecItemNotFound else {
            return .unavailable
        }

        var addition = query
        addition[kSecValueData] = data
        return SecItemAdd(addition as CFDictionary, nil) == errSecSuccess
            ? .stored
            : .unavailable
    }

    func delete(
        service: String,
        account: String
    ) -> PersonalKeychainBackendDeleteResult {
        let status = SecItemDelete(
            baseQuery(service: service, account: account) as CFDictionary
        )

        switch status {
        case errSecSuccess, errSecItemNotFound:
            return .deletedOrMissing
        default:
            return .unavailable
        }
    }

    private func baseQuery(
        service: String,
        account: String
    ) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
    }
}
