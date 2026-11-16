import Dispatch
import Foundation
@testable import TaskMonitorCore
import Testing

@Suite("Antigravity Stop notifier")
struct AntigravityNotifierTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_794_928_645)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test("Consecutive root turns produce distinct safe actions and ignore sensitive fields")
    func consecutiveRootTurnsNotifyDistinctly() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")
        let fullWorkspace = "/Users/example/Private Workspace/Fictional Antigravity Project"

        #expect(try notifier.processEvent(from: try sessionStartData(conversationId: "conv-root-1")) == nil)
        #expect(try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-root-1",
            invocationNum: 0,
            initialNumSteps: 1
        )) == nil)

        let turn1Action = try #require(try notifier.processEvent(
            from: try stopData(
                conversationId: "conv-root-1",
                workspacePaths: [fullWorkspace],
                cwd: "/Users/example/Other",
                extraFields: [
                    "lastUserInput": "Private user prompt that must never leak.",
                    "transcriptPath": "/Users/example/.gemini/antigravity/transcript.jsonl",
                    "artifactDirectoryPath": "/Users/example/.gemini/antigravity/artifacts",
                    "error": "Secret error text that must be ignored."
                ]
            ),
            observedAt: fixedDate,
            timeZone: utc
        ))

        #expect(turn1Action.projectName == "Fictional Antigravity Project")
        #expect(turn1Action.attemptKey.count == 64)
        #expect(turn1Action.message == """
        Antigravity 本轮已结束

        项目：Fictional Antigravity Project
        设备：Mac mini
        时间：2026-11-17 15:17:25
        """)
        #expect(!turn1Action.message.contains(fullWorkspace))
        #expect(!turn1Action.message.contains("conv-root-1"))
        #expect(!turn1Action.message.contains("Private user prompt"))
        #expect(!turn1Action.message.contains("transcript"))
        #expect(!turn1Action.message.contains("Secret error"))

        // Turn 2 in the same conversation: executionNum resets to 0, initialNumSteps advances to 3.
        #expect(try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-root-1",
            invocationNum: 0,
            initialNumSteps: 3
        )) == nil)

        let turn2Action = try #require(try notifier.processEvent(
            from: try stopData(
                conversationId: "conv-root-1",
                executionNum: 0,
                workspacePaths: [fullWorkspace]
            ),
            observedAt: fixedDate.addingTimeInterval(60),
            timeZone: utc
        ))

        #expect(turn2Action.attemptKey != turn1Action.attemptKey)
        #expect(turn2Action.message.contains("Antigravity 本轮已结束"))
        #expect(turn2Action.message.contains("时间：2026-11-17 15:18:25"))
    }

    @Test("Duplicate Stop delivers only once via PersonalAttemptLedger")
    func duplicateStopDeliversOnce() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let ledger = PersonalAttemptLedger(
            directory: temporary.appendingPathComponent("attempts", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "MacBook")

        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-dup"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-dup",
            invocationNum: 0,
            initialNumSteps: 1
        ))

        let firstAction = try #require(try notifier.processEvent(
            from: try stopData(conversationId: "conv-dup"),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let secondAction = try #require(try notifier.processEvent(
            from: try stopData(conversationId: "conv-dup"),
            observedAt: fixedDate.addingTimeInterval(5),
            timeZone: utc
        ))
        #expect(firstAction.attemptKey == secondAction.attemptKey)
        #expect(firstAction.message.contains("设备：MacBook"))

        let delivery = FakeDeliveryClient(response: .accepted)
        let runner = PersonalNotificationRunner(
            ledger: ledger,
            credentialSource: StaticCredentialSource(
                credentials: PersonalCredentials(
                    botToken: ["123456789", ":", "FICTIONAL_token_1234567890"].joined(),
                    chatTarget: "fictional-chat"
                )
            ),
            deliveryClient: delivery
        )

        #expect(try runner.run(firstAction) == .accepted)
        #expect(try runner.run(secondAction) == .duplicate)
        #expect(delivery.calls == 1)
    }

    @Test("Background task non-idle Stop is ignored and wake-up idle Stop notifies once")
    func backgroundTaskWakeUpNotifiesWhenFullyIdle() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-bg"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-bg",
            invocationNum: 0,
            initialNumSteps: 3
        ))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-bg",
            invocationNum: 1,
            initialNumSteps: 6
        ))

        let nonIdle = try notifier.processEvent(
            from: try stopData(conversationId: "conv-bg", fullyIdle: false),
            observedAt: fixedDate,
            timeZone: utc
        )
        #expect(nonIdle == nil)

        // Background command completes -> agent wakes up at step 7 and finishes cleanly.
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-bg",
            invocationNum: 0,
            initialNumSteps: 7
        ))
        let idle = try #require(try notifier.processEvent(
            from: try stopData(conversationId: "conv-bg", fullyIdle: true),
            observedAt: fixedDate.addingTimeInterval(10),
            timeZone: utc
        ))
        #expect(idle.attemptKey.count == 64)
    }

    @Test("Parallel independent conversations stay isolated")
    func parallelConversationsAreIsolated() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-alpha"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-alpha",
            invocationNum: 0,
            initialNumSteps: 1
        ))

        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-beta"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-beta",
            invocationNum: 0,
            initialNumSteps: 1
        ))

        let alpha = try #require(try notifier.processEvent(
            from: try stopData(conversationId: "conv-alpha", workspacePaths: ["/tmp/AlphaProj"]),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let beta = try #require(try notifier.processEvent(
            from: try stopData(conversationId: "conv-beta", workspacePaths: ["/tmp/BetaProj"]),
            observedAt: fixedDate,
            timeZone: utc
        ))

        #expect(alpha.attemptKey != beta.attemptKey)
        #expect(alpha.projectName == "AlphaProj")
        #expect(beta.projectName == "BetaProj")
    }

    @Test("Subagent conversations never notify, including follow-up messages")
    func subagentConversationsAreSuppressed() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-subagent"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-subagent",
            invocationNum: 0,
            initialNumSteps: 0
        ))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-subagent",
            invocationNum: 1,
            initialNumSteps: 3
        ))
        #expect(try notifier.processEvent(from: try stopData(conversationId: "conv-subagent")) == nil)

        // Follow-up send_message to the same subagent starts with initialNumSteps > 0,
        // but role remains .subagent from initial classification.
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-subagent",
            invocationNum: 0,
            initialNumSteps: 5
        ))
        #expect(try notifier.processEvent(from: try stopData(conversationId: "conv-subagent")) == nil)

        // Even without SessionStart, initialNumSteps == 0 on invocationNum 0 suppresses.
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-subagent-no-start",
            invocationNum: 0,
            initialNumSteps: 0
        ))
        #expect(try notifier.processEvent(from: try stopData(conversationId: "conv-subagent-no-start")) == nil)
    }

    @Test("Resumed root conversation without SessionStart works when initialNumSteps >= 1")
    func resumedRootConversationWorks() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-resumed",
            invocationNum: 0,
            initialNumSteps: 72
        ))
        let action = try #require(try notifier.processEvent(
            from: try stopData(conversationId: "conv-resumed", workspacePaths: ["/tmp/ResumedProj"]),
            observedAt: fixedDate,
            timeZone: utc
        ))
        #expect(action.projectName == "ResumedProj")
    }

    @Test("Errors, cancellations, limits, continuations, missing state, and malformed inputs are ignored")
    func unsupportedAndMalformedStopsAreIgnored() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        // Stop without prior PreInvocation fails closed.
        #expect(try notifier.processEvent(from: try stopData(conversationId: "conv-unseen")) == nil)

        // Register a valid root conversation first.
        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-cases"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-cases",
            invocationNum: 0,
            initialNumSteps: 1
        ))

        let rejectedStops: [Data] = [
            Data("{".utf8),
            Data(),
            Data(repeating: 0x20, count: AntigravityNotifier.maximumInputBytes + 1),
            try stopData(conversationId: "conv-cases", terminationReason: "ERROR"),
            try stopData(conversationId: "conv-cases", terminationReason: "USER_CANCELED"),
            try stopData(conversationId: "conv-cases", terminationReason: "MAX_INVOCATIONS"),
            try stopData(conversationId: "conv-cases", terminationReason: "MAX_TOKEN_BUDGET_EXCEEDED"),
            try stopData(conversationId: "conv-cases", continuationActive: true),
            try stopData(conversationId: "conv-cases", continuationActive: nil),
            try stopData(conversationId: "conv-cases", fullyIdle: false),
            try stopData(conversationId: "conv-cases", fullyIdle: nil),
            try jsonData([
                "hookEventName": "PostInvocation",
                "conversationId": "conv-cases"
            ]),
            try jsonData([
                "hookEventName": "Stop",
                "conversationId": "",
                "terminationReason": "NO_TOOL_CALL",
                "fullyIdle": true,
                "continuationActive": false
            ])
        ]

        for payload in rejectedStops {
            #expect(try notifier.processEvent(from: payload) == nil)
        }
    }

    @Test("Project name falls back from workspacePaths to cwd to fallback string")
    func projectNameFallbacks() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let store = AntigravityConversationStateStore(
            directory: temporary.appendingPathComponent("conversations", isDirectory: true)
        )
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        _ = try notifier.processEvent(from: try sessionStartData(conversationId: "conv-proj"))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "conv-proj",
            invocationNum: 0,
            initialNumSteps: 1
        ))

        let fromCwd = try #require(try notifier.processEvent(
            from: try stopData(
                conversationId: "conv-proj",
                workspacePaths: ["/"],
                cwd: "/Users/example/FallbackCwdProj"
            ),
            observedAt: fixedDate,
            timeZone: utc
        ))
        #expect(fromCwd.projectName == "FallbackCwdProj")

        let noProject = try #require(try notifier.processEvent(
            from: try stopData(
                conversationId: "conv-proj",
                workspacePaths: [],
                cwd: nil
            ),
            observedAt: fixedDate,
            timeZone: utc
        ))
        #expect(noProject.projectName == AntigravityNotifier.fallbackProjectName)
        #expect(!noProject.message.contains("/Users/"))
    }

    @Test("Conversation state files use private permissions and anonymous hashes only")
    func stateFilesArePrivateAndAnonymous() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let convDir = temporary.appendingPathComponent("conversations", isDirectory: true)
        let store = AntigravityConversationStateStore(directory: convDir)
        let notifier = AntigravityNotifier(stateStore: store, deviceLabel: "Mac mini")

        _ = try notifier.processEvent(from: try sessionStartData(
            conversationId: "sensitive-conv-id-123",
            extraFields: [
                "lastUserInput": "Sensitive secret input",
                "transcriptPath": "/Users/example/secret-transcript.jsonl"
            ]
        ))
        _ = try notifier.processEvent(from: try preInvocationData(
            conversationId: "sensitive-conv-id-123",
            invocationNum: 0,
            initialNumSteps: 1
        ))

        let files = try FileManager.default.contentsOfDirectory(
            at: convDir,
            includingPropertiesForKeys: nil
        )
        #expect(files.count == 1)
        let stateFile = try #require(files.first)
        #expect(try permissions(at: convDir) == 0o700)
        #expect(try permissions(at: stateFile) == 0o600)

        let text = try String(contentsOf: stateFile, encoding: .utf8)
        #expect(!text.contains("sensitive-conv-id-123"))
        #expect(!text.contains("Sensitive secret"))
        #expect(!text.contains("transcript"))
        #expect(text.contains("\"role\":\"root\""))
        #expect(text.contains("\"turnStartSteps\":1"))
    }

    @Test("Antigravity Keychain service stays completely separate from Codex service")
    func keychainServiceIsIsolatedFromCodex() {
        #expect(AntigravityNotifier.keychainService == "com.hugh.antigravity-telegram-notifier.v0-personal")
        #expect(AntigravityNotifier.keychainService != PersonalKeychainStore.service)
        let store = PersonalKeychainStore(service: AntigravityNotifier.keychainService)
        #expect(store.service == AntigravityNotifier.keychainService)
    }

    private func sessionStartData(
        conversationId: String,
        extraFields: [String: Any] = [:]
    ) throws -> Data {
        var object: [String: Any] = [
            "hookEventName": "SessionStart",
            "conversationId": conversationId
        ]
        for (key, value) in extraFields {
            object[key] = value
        }
        return try jsonData(object)
    }

    private func preInvocationData(
        conversationId: String,
        invocationNum: Int,
        initialNumSteps: Int
    ) throws -> Data {
        try jsonData([
            "hookEventName": "PreInvocation",
            "conversationId": conversationId,
            "invocationNum": invocationNum,
            "initialNumSteps": initialNumSteps
        ])
    }

    private func stopData(
        conversationId: String,
        executionNum: Int = 0,
        terminationReason: String = "NO_TOOL_CALL",
        fullyIdle: Bool? = true,
        continuationActive: Bool? = false,
        workspacePaths: [String]? = ["/Users/example/Sample Project"],
        cwd: String? = "/Users/example/Sample Project",
        extraFields: [String: Any] = [:]
    ) throws -> Data {
        var object: [String: Any] = [
            "hookEventName": "Stop",
            "conversationId": conversationId,
            "executionNum": executionNum,
            "terminationReason": terminationReason
        ]
        if let fullyIdle {
            object["fullyIdle"] = fullyIdle
        }
        if let continuationActive {
            object["continuationActive"] = continuationActive
        }
        if let workspacePaths {
            object["workspacePaths"] = workspacePaths
        }
        if let cwd {
            object["cwd"] = cwd
        }
        for (key, value) in extraFields {
            object[key] = value
        }
        return try jsonData(object)
    }

    private func jsonData(_ object: Any) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("antigravity-notifier-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    private func permissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let number = try #require(attributes[.posixPermissions] as? NSNumber)
        return number.intValue & 0o777
    }
}

private struct StaticCredentialSource: PersonalCredentialSource, Sendable {
    let credentials: PersonalCredentials?

    func loadCredentials() -> PersonalCredentials? {
        credentials
    }
}

private final class FakeDeliveryClient: PersonalDeliveryClient, @unchecked Sendable {
    private let lock = NSLock()
    private let response: PersonalDeliveryResponse
    private var callCount = 0

    init(response: PersonalDeliveryResponse) {
        self.response = response
    }

    var calls: Int {
        lock.withLock { callCount }
    }

    func send(
        message: String,
        credentials: PersonalCredentials
    ) -> PersonalDeliveryResponse {
        lock.withLock {
            callCount += 1
        }
        return response
    }
}
