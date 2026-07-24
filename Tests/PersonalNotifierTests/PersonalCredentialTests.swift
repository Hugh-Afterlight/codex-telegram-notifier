import Foundation
@testable import TaskMonitorCore
import Testing

@Suite("Personal credential store", .serialized)
struct PersonalCredentialTests {
    private let botToken = [
        "123456789",
        ":",
        "FICTIONAL_token-1234567890"
    ].joined()
    private let chatTarget = ["-", "100", "1234567890"].joined()

    @Test("The public import kinds stay narrow and stable")
    func fixedKinds() {
        #expect(PersonalCredentialKind(rawValue: "bot-token") == .botToken)
        #expect(PersonalCredentialKind(rawValue: "chat-target") == .chatTarget)
        #expect(PersonalCredentialKind(rawValue: "telegram-bot-token") == nil)
        #expect(PersonalCredentialKind(rawValue: "other") == nil)
        #expect(
            PersonalKeychainStore.service
                == "com.hugh.codex-telegram-notifier.v0-personal"
        )
    }

    @Test("Valid values use only the fixed service and two fixed accounts")
    func storesAndLoadsFixedItems() throws {
        let backend = FakePersonalKeychainBackend()
        let store = PersonalKeychainStore(backend: backend)

        #expect(store.store(botToken, for: .botToken) == .stored)
        #expect(store.store(chatTarget, for: .chatTarget) == .stored)
        #expect(store.configurationStatus() == .configured)

        let loaded = try #require(store.loadCredentials())
        #expect(loaded.botToken == botToken)
        #expect(loaded.chatTarget == chatTarget)

        #expect(
            Set(backend.storeRequests.map(\.service))
                == [PersonalKeychainStore.service]
        )
        #expect(
            Set(backend.storeRequests.map(\.account))
                == ["telegram-bot-token", "telegram-chat-target"]
        )
        #expect(
            backend.storeRequests.map(\.data)
                == [Data(botToken.utf8), Data(chatTarget.utf8)]
        )
        #expect(
            backend.readRequests.allSatisfy {
                $0.failIfAuthenticationRequired
            }
        )
        #expect(
            backend.storeRequests.allSatisfy {
                $0.service != botToken
                    && $0.service != chatTarget
                    && $0.account != botToken
                    && $0.account != chatTarget
            }
        )
    }

    @Test("Invalid values are rejected before the Keychain boundary")
    func rejectsInvalidValues() {
        let backend = FakePersonalKeychainBackend()
        let store = PersonalKeychainStore(backend: backend)

        #expect(store.store("not-a-token", for: .botToken) == .invalid)
        #expect(store.store("12345678:bad value", for: .botToken) == .invalid)
        #expect(store.store("chat target", for: .chatTarget) == .invalid)
        #expect(store.store("", for: .chatTarget) == .invalid)
        #expect(
            store.store(
                String(repeating: "x", count: 513),
                for: .chatTarget
            ) == .invalid
        )
        #expect(backend.storeRequests.isEmpty)
    }

    @Test("Missing, locked, malformed, and failed writes stay safely classified")
    func safeFailureClassification() {
        let missingBackend = FakePersonalKeychainBackend()
        let missingStore = PersonalKeychainStore(backend: missingBackend)
        #expect(missingStore.configurationStatus() == .missing)
        #expect(missingStore.loadCredentials() == nil)

        let unavailableBackend = FakePersonalKeychainBackend()
        unavailableBackend.unavailableReadAccounts.insert("telegram-bot-token")
        let unavailableStore = PersonalKeychainStore(backend: unavailableBackend)
        #expect(unavailableStore.configurationStatus() == .unavailable)
        #expect(unavailableStore.loadCredentials() == nil)
        #expect(
            unavailableBackend.readRequests.allSatisfy {
                $0.failIfAuthenticationRequired
            }
        )

        let malformedBackend = FakePersonalKeychainBackend()
        malformedBackend.items["telegram-bot-token"] = Data([0xFF])
        malformedBackend.items["telegram-chat-target"] = Data(chatTarget.utf8)
        let malformedStore = PersonalKeychainStore(backend: malformedBackend)
        #expect(malformedStore.configurationStatus() == .unavailable)
        #expect(malformedStore.loadCredentials() == nil)

        let failedWriteBackend = FakePersonalKeychainBackend()
        failedWriteBackend.storeUnavailable = true
        let failedWriteStore = PersonalKeychainStore(backend: failedWriteBackend)
        #expect(
            failedWriteStore.store(botToken, for: .botToken) == .unavailable
        )
    }

    @Test("Deletion targets exactly the two owned accounts")
    func exactDeletion() {
        let backend = FakePersonalKeychainBackend()
        backend.items = [
            "telegram-bot-token": Data(botToken.utf8),
            "telegram-chat-target": Data(chatTarget.utf8),
            "unrelated-account": Data("must-remain".utf8)
        ]
        let store = PersonalKeychainStore(backend: backend)

        #expect(store.deleteCredentials() == .deleted)
        #expect(
            Set(backend.deleteRequests.map(\.account))
                == ["telegram-bot-token", "telegram-chat-target"]
        )
        #expect(
            Set(backend.deleteRequests.map(\.service))
                == [PersonalKeychainStore.service]
        )
        #expect(backend.items["unrelated-account"] == Data("must-remain".utf8))
    }

    @Test("Any deletion failure is unavailable without touching other accounts")
    func deletionFailure() {
        let backend = FakePersonalKeychainBackend()
        backend.unavailableDeleteAccounts.insert("telegram-chat-target")
        let store = PersonalKeychainStore(backend: backend)

        #expect(store.deleteCredentials() == .unavailable)
        #expect(backend.deleteRequests.count == 2)
    }
}

private struct KeychainReadRequest {
    let service: String
    let account: String
    let failIfAuthenticationRequired: Bool
}

private struct KeychainStoreRequest {
    let data: Data
    let service: String
    let account: String
}

private struct KeychainDeleteRequest {
    let service: String
    let account: String
}

private final class FakePersonalKeychainBackend:
    PersonalKeychainBackend,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var storedItems: [String: Data] = [:]
    private var recordedReads: [KeychainReadRequest] = []
    private var recordedStores: [KeychainStoreRequest] = []
    private var recordedDeletes: [KeychainDeleteRequest] = []
    private var failedReadAccounts: Set<String> = []
    private var failedDeleteAccounts: Set<String> = []
    private var shouldFailStore = false

    var items: [String: Data] {
        get { lock.withLock { storedItems } }
        set { lock.withLock { storedItems = newValue } }
    }

    var readRequests: [KeychainReadRequest] {
        lock.withLock { recordedReads }
    }

    var storeRequests: [KeychainStoreRequest] {
        lock.withLock { recordedStores }
    }

    var deleteRequests: [KeychainDeleteRequest] {
        lock.withLock { recordedDeletes }
    }

    var unavailableReadAccounts: Set<String> {
        get { lock.withLock { failedReadAccounts } }
        set { lock.withLock { failedReadAccounts = newValue } }
    }

    var unavailableDeleteAccounts: Set<String> {
        get { lock.withLock { failedDeleteAccounts } }
        set { lock.withLock { failedDeleteAccounts = newValue } }
    }

    var storeUnavailable: Bool {
        get { lock.withLock { shouldFailStore } }
        set { lock.withLock { shouldFailStore = newValue } }
    }

    func read(
        service: String,
        account: String,
        failIfAuthenticationRequired: Bool
    ) -> PersonalKeychainBackendReadResult {
        lock.withLock {
            recordedReads.append(
                KeychainReadRequest(
                    service: service,
                    account: account,
                    failIfAuthenticationRequired: failIfAuthenticationRequired
                )
            )
            if failedReadAccounts.contains(account) {
                return .unavailable
            }
            guard let data = storedItems[account] else {
                return .missing
            }
            return .data(data)
        }
    }

    func store(
        data: Data,
        service: String,
        account: String
    ) -> PersonalKeychainBackendStoreResult {
        lock.withLock {
            recordedStores.append(
                KeychainStoreRequest(
                    data: data,
                    service: service,
                    account: account
                )
            )
            guard !shouldFailStore else {
                return .unavailable
            }
            storedItems[account] = data
            return .stored
        }
    }

    func delete(
        service: String,
        account: String
    ) -> PersonalKeychainBackendDeleteResult {
        lock.withLock {
            recordedDeletes.append(
                KeychainDeleteRequest(service: service, account: account)
            )
            guard !failedDeleteAccounts.contains(account) else {
                return .unavailable
            }
            storedItems.removeValue(forKey: account)
            return .deletedOrMissing
        }
    }
}
