import Dispatch
import Foundation
import TaskMonitorCore
import Testing

@Suite("Personal Stop notifier")
struct PersonalNotifierTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_721_732_645)
    private let utc = TimeZone(secondsFromGMT: 0)!

    @Test("A valid root Stop creates only the fixed safe message")
    func validStopCreatesFixedMessage() throws {
        let fullPath = "/Users/example/Private Workspace/Fictional Project"
        let input = try jsonData([
            "session_id": "fictional-session-alpha",
            "turn_id": "fictional-turn-001",
            "cwd": fullPath,
            "hook_event_name": "Stop",
            "stop_hook_active": false,
            "prompt": "Private fictional prompt that must be ignored.",
            "last_assistant_message": "Private fictional answer that must be ignored.",
            "transcript_path": "/Users/example/private-transcript.jsonl",
            "future_field": ["nested": "ignored"]
        ])

        let action = try #require(
            PersonalNotifier().makeAction(
                from: input,
                observedAt: fixedDate,
                timeZone: utc
            )
        )

        #expect(action.source == .codex)
        #expect(action.projectName == "Fictional Project")
        #expect(action.attemptKey.count == 64)
        #expect(action.message == """
        Codex 本轮已结束

        项目：Fictional Project
        时间：2024-07-23 11:04:05
        """)
        #expect(!action.message.contains(fullPath))
        #expect(!action.message.contains("fictional-session-alpha"))
        #expect(!action.message.contains("fictional-turn-001"))
        #expect(!action.message.contains("Private fictional"))
        #expect(!action.message.contains("transcript"))
    }

    @Test("A Claude Code root Stop is recognised through its prompt identifier")
    func validClaudeCodeStopCreatesFixedMessage() throws {
        let fullPath = "/Users/example/Private Workspace/Fictional Project"
        let input = try jsonData([
            "session_id": "fictional-session-alpha",
            "prompt_id": "fictional-prompt-001",
            "cwd": fullPath,
            "hook_event_name": "Stop",
            "stop_hook_active": false,
            "permission_mode": "auto",
            "effort": ["level": "high"],
            "future_field": ["nested": "ignored"]
        ])

        let action = try #require(
            PersonalNotifier().makeAction(
                from: input,
                observedAt: fixedDate,
                timeZone: utc
            )
        )

        #expect(action.source == .claudeCode)
        #expect(action.projectName == "Fictional Project")
        #expect(action.attemptKey.count == 64)
        #expect(action.message == """
        Claude Code 本轮已结束

        项目：Fictional Project
        时间：2024-07-23 11:04:05
        """)
        #expect(!action.message.contains(fullPath))
        #expect(!action.message.contains("fictional-session-alpha"))
        #expect(!action.message.contains("fictional-prompt-001"))
        #expect(!action.message.contains("auto"))
    }

    @Test("A device label names the machine without changing anything else")
    func deviceLabelNamesTheMachine() throws {
        let codex = try #require(PersonalNotifier().makeAction(
            from: try stopData(),
            deviceLabel: "MacBook",
            observedAt: fixedDate,
            timeZone: utc
        ))
        let claudeCode = try #require(PersonalNotifier().makeAction(
            from: try claudeCodeStopData(),
            deviceLabel: "Mac mini",
            observedAt: fixedDate,
            timeZone: utc
        ))
        let unlabelled = try #require(PersonalNotifier().makeAction(
            from: try stopData(),
            observedAt: fixedDate,
            timeZone: utc
        ))

        #expect(codex.message == """
        Codex MacBook 本轮已结束

        项目：Fictional Project
        时间：2024-07-23 11:04:05
        """)
        #expect(claudeCode.message == """
        Claude Code Mac mini 本轮已结束

        项目：Fictional Project
        时间：2024-07-23 11:04:05
        """)
        #expect(unlabelled.message.hasPrefix("Codex 本轮已结束"))
        #expect(codex.attemptKey == unlabelled.attemptKey)
    }

    @Test("An unsafe device label degrades to the host name alone")
    func unsafeDeviceLabelsAreDropped() throws {
        let notifier = PersonalNotifier()
        let rejected = [
            "",
            "   ",
            "Mac\nmini",
            "Mac\u{0007}mini",
            String(repeating: "a", count: 25),
            String(repeating: "字", count: 22)
        ]

        for label in rejected {
            let action = try #require(notifier.makeAction(
                from: try stopData(),
                deviceLabel: label,
                observedAt: fixedDate,
                timeZone: utc
            ))
            #expect(action.message.hasPrefix("Codex 本轮已结束"))
        }

        // Surrounding whitespace is normalised rather than rejected, matching
        // how the project display name is derived.
        for padded in [" MacBook", "MacBook ", "  MacBook  "] {
            let action = try #require(notifier.makeAction(
                from: try stopData(),
                deviceLabel: padded,
                observedAt: fixedDate,
                timeZone: utc
            ))
            #expect(action.message.hasPrefix("Codex MacBook 本轮已结束"))
        }
    }

    @Test("One round identifier claims separate markers per host")
    func hostsKeepSeparateAttemptNamespaces() throws {
        let notifier = PersonalNotifier()
        let codex = try #require(notifier.makeAction(
            from: try stopData(sessionID: "shared", turnID: "shared-round")
        ))
        let claudeCode = try #require(notifier.makeAction(
            from: try claudeCodeStopData(sessionID: "shared", promptID: "shared-round")
        ))

        #expect(codex.source == .codex)
        #expect(claudeCode.source == .claudeCode)
        #expect(codex.attemptKey != claudeCode.attemptKey)
    }

    @Test("An absent continuation flag is a normal round, not a silent stop")
    func absentContinuationFlagStillNotifies() throws {
        let notifier = PersonalNotifier()
        let codex = try #require(notifier.makeAction(
            from: try jsonData([
                "session_id": "fictional-session",
                "turn_id": "fictional-turn",
                "cwd": "/tmp/Fictional Project",
                "hook_event_name": "Stop"
            ])
        ))
        let claudeCode = try #require(notifier.makeAction(
            from: try jsonData([
                "session_id": "fictional-session",
                "prompt_id": "fictional-prompt",
                "cwd": "/tmp/Fictional Project",
                "hook_event_name": "Stop"
            ])
        ))

        #expect(codex.source == .codex)
        #expect(claudeCode.source == .claudeCode)
        #expect(codex.projectName == "Fictional Project")
        #expect(claudeCode.projectName == "Fictional Project")
    }

    @Test("Round identity is stable, length separated, and distinguishes turns")
    func anonymousRoundIdentity() throws {
        let notifier = PersonalNotifier()
        let first = try #require(notifier.makeAction(
            from: try stopData(sessionID: "ab", turnID: "c"),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let repeated = try #require(notifier.makeAction(
            from: try stopData(sessionID: "ab", turnID: "c"),
            observedAt: fixedDate.addingTimeInterval(10),
            timeZone: utc
        ))
        let repartitioned = try #require(notifier.makeAction(
            from: try stopData(sessionID: "a", turnID: "bc"),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let nextTurn = try #require(notifier.makeAction(
            from: try stopData(sessionID: "ab", turnID: "d"),
            observedAt: fixedDate,
            timeZone: utc
        ))

        #expect(first.attemptKey == repeated.attemptKey)
        #expect(first.attemptKey != repartitioned.attemptKey)
        #expect(first.attemptKey != nextTurn.attemptKey)
        #expect(!first.attemptKey.contains("ab"))
    }

    @Test("Unsupported, malformed, continuation, and incomplete inputs are ignored")
    func invalidInputsAreIgnored() throws {
        let notifier = PersonalNotifier()
        let cases: [Data] = [
            Data("{".utf8),
            try jsonData([
                "session_id": "session",
                "turn_id": "turn",
                "hook_event_name": "SubagentStop",
                "stop_hook_active": false
            ]),
            try jsonData([
                "session_id": "session",
                "turn_id": "turn",
                "hook_event_name": "Stop",
                "stop_hook_active": true
            ]),
            try jsonData([
                "session_id": "",
                "turn_id": "turn",
                "hook_event_name": "Stop",
                "stop_hook_active": false
            ]),
            try jsonData([
                "session_id": "session",
                "turn_id": " ",
                "hook_event_name": "Stop",
                "stop_hook_active": false
            ]),
            try jsonData([
                "session_id": "session",
                "hook_event_name": "Stop",
                "stop_hook_active": false
            ]),
            try jsonData([
                "session_id": "session",
                "prompt_id": " ",
                "hook_event_name": "Stop",
                "stop_hook_active": false
            ]),
            try jsonData([
                "session_id": "session",
                "prompt_id": "",
                "hook_event_name": "Stop",
                "stop_hook_active": false
            ]),
            try jsonData([
                "session_id": "session",
                "prompt_id": "prompt",
                "hook_event_name": "Stop",
                "stop_hook_active": true
            ])
        ]

        for input in cases {
            #expect(notifier.makeAction(from: input) == nil)
        }

        let oversized = Data(repeating: 0x20, count: PersonalNotifier.maximumInputBytes + 1)
        #expect(notifier.makeAction(from: oversized) == nil)
    }

    @Test("Project display name never exposes a full or unsafe path")
    func safeProjectNames() throws {
        let notifier = PersonalNotifier()

        let missing = try #require(notifier.makeAction(
            from: try stopData(cwd: nil),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let root = try #require(notifier.makeAction(
            from: try stopData(cwd: "/"),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let control = try #require(notifier.makeAction(
            from: try stopData(cwd: "/Users/example/unsafe\nname"),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let overlong = try #require(notifier.makeAction(
            from: try stopData(cwd: "/tmp/" + String(repeating: "a", count: 81)),
            observedAt: fixedDate,
            timeZone: utc
        ))

        #expect(missing.projectName == PersonalNotifier.fallbackProjectName)
        #expect(root.projectName == PersonalNotifier.fallbackProjectName)
        #expect(control.projectName == PersonalNotifier.fallbackProjectName)
        #expect(overlong.projectName == PersonalNotifier.fallbackProjectName)
        #expect(!missing.message.contains("/Users/"))
    }

    @Test("Ledger stores one anonymous marker with private permissions")
    func ledgerClaimsOnlyOnce() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let action = try #require(PersonalNotifier().makeAction(
            from: try stopData(
                sessionID: "ledger-sensitive-session",
                turnID: "ledger-sensitive-turn",
                cwd: "/Users/example/Ledger Project"
            ),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let ledger = PersonalAttemptLedger(
            directory: temporary.appendingPathComponent("attempts", isDirectory: true)
        )

        #expect(try ledger.claim(action))
        #expect(try !ledger.claim(action))

        let files = try FileManager.default.contentsOfDirectory(
            at: ledger.directory,
            includingPropertiesForKeys: nil
        )
        let marker = try #require(files.only)
        let directoryMode = try permissions(at: ledger.directory)
        let markerMode = try permissions(at: marker)
        let markerText = try String(contentsOf: marker, encoding: .utf8)

        #expect(directoryMode == 0o700)
        #expect(markerMode == 0o600)
        #expect(marker.lastPathComponent == "attempt-\(action.attemptKey).json")
        #expect(markerText.contains("\"schema_version\":1"))
        #expect(markerText.contains("\"claimed_at_unix_milliseconds\":1721732645000"))
        #expect(!markerText.contains("ledger-sensitive"))
        #expect(!markerText.contains("/Users/"))
        #expect(!markerText.contains("Ledger Project"))
    }

    @Test("Concurrent duplicate Stop claims have one winner")
    func concurrentClaimHasOneWinner() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let action = try #require(PersonalNotifier().makeAction(
            from: try stopData(),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let ledger = PersonalAttemptLedger(
            directory: temporary.appendingPathComponent("attempts", isDirectory: true)
        )
        let counter = LockedCounter()

        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            if (try? ledger.claim(action)) == true {
                counter.increment()
            }
        }

        #expect(counter.value == 1)
        #expect(
            try FileManager.default.contentsOfDirectory(
                at: ledger.directory,
                includingPropertiesForKeys: nil
            ).count == 1
        )
    }

    @Test("Concurrent duplicate Stop runs call delivery exactly once")
    func concurrentRunnerDeliversOnce() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let action = try #require(PersonalNotifier().makeAction(
            from: try stopData(),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let delivery = FakeDeliveryClient(response: .accepted)
        let runner = PersonalNotificationRunner(
            ledger: PersonalAttemptLedger(
                directory: temporary.appendingPathComponent("attempts", isDirectory: true)
            ),
            credentialSource: StaticCredentialSource(
                credentials: PersonalCredentials(
                    botToken: "fictional-token",
                    chatTarget: "fictional-chat"
                )
            ),
            deliveryClient: delivery
        )
        let outcomes = LockedOutcomeCounts()

        DispatchQueue.concurrentPerform(iterations: 100) { _ in
            do {
                outcomes.record(try runner.run(action))
            } catch {
                outcomes.recordError()
            }
        }

        #expect(delivery.calls == 1)
        #expect(outcomes.accepted == 1)
        #expect(outcomes.duplicates == 99)
        #expect(outcomes.errors == 0)
    }

    @Test("Offline outcomes are deterministic and never retry")
    func offlineDeliveryOutcomes() throws {
        let credentials = PersonalCredentials(
            botToken: "fictional-token",
            chatTarget: "fictional-chat"
        )

        let accepted = try runOutcome(
            credentials: credentials,
            response: .accepted
        )
        #expect(accepted.result == .accepted)
        #expect(accepted.deliveryCalls == 1)

        let rejected = try runOutcome(
            credentials: credentials,
            response: .rejected
        )
        #expect(rejected.result == .rejected)
        #expect(rejected.deliveryCalls == 1)

        let timedOut = try runOutcome(
            credentials: credentials,
            response: .timedOut,
            runDuplicate: true
        )
        #expect(timedOut.result == .resultUnknown)
        #expect(timedOut.duplicateResult == .duplicate)
        #expect(timedOut.deliveryCalls == 1)

        let notConfigured = try runOutcome(
            credentials: nil,
            response: .accepted
        )
        #expect(notConfigured.result == .claimedButNotConfigured)
        #expect(notConfigured.deliveryCalls == 0)
    }

    @Test("Different valid rounds get independent attempt markers")
    func distinctRoundsAreIndependent() throws {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let ledger = PersonalAttemptLedger(
            directory: temporary.appendingPathComponent("attempts", isDirectory: true)
        )
        let first = try #require(PersonalNotifier().makeAction(
            from: try stopData(turnID: "turn-one")
        ))
        let second = try #require(PersonalNotifier().makeAction(
            from: try stopData(turnID: "turn-two")
        ))

        #expect(try ledger.claim(first))
        #expect(try ledger.claim(second))
        #expect(
            try FileManager.default.contentsOfDirectory(
                at: ledger.directory,
                includingPropertiesForKeys: nil
            ).count == 2
        )
    }

    private func runOutcome(
        credentials: PersonalCredentials?,
        response: PersonalDeliveryResponse,
        runDuplicate: Bool = false
    ) throws -> (
        result: PersonalAttemptResult,
        duplicateResult: PersonalAttemptResult?,
        deliveryCalls: Int
    ) {
        let temporary = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: temporary) }

        let action = try #require(PersonalNotifier().makeAction(
            from: try stopData(),
            observedAt: fixedDate,
            timeZone: utc
        ))
        let delivery = FakeDeliveryClient(response: response)
        let runner = PersonalNotificationRunner(
            ledger: PersonalAttemptLedger(
                directory: temporary.appendingPathComponent("attempts", isDirectory: true)
            ),
            credentialSource: StaticCredentialSource(credentials: credentials),
            deliveryClient: delivery
        )

        let first = try runner.run(action)
        let duplicate = runDuplicate ? try runner.run(action) : nil
        return (first, duplicate, delivery.calls)
    }

    private func stopData(
        sessionID: String = "fictional-session",
        turnID: String = "fictional-turn",
        cwd: String? = "/tmp/Fictional Project"
    ) throws -> Data {
        var object: [String: Any] = [
            "session_id": sessionID,
            "turn_id": turnID,
            "hook_event_name": "Stop",
            "stop_hook_active": false
        ]
        if let cwd {
            object["cwd"] = cwd
        }
        return try jsonData(object)
    }

    private func claudeCodeStopData(
        sessionID: String = "fictional-session",
        promptID: String = "fictional-prompt",
        cwd: String? = "/tmp/Fictional Project"
    ) throws -> Data {
        var object: [String: Any] = [
            "session_id": sessionID,
            "prompt_id": promptID,
            "hook_event_name": "Stop",
            "stop_hook_active": false
        ]
        if let cwd {
            object["cwd"] = cwd
        }
        return try jsonData(object)
    }

    private func jsonData(_ object: [String: Any]) throws -> Data {
        try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }

    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("codex-personal-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    private func permissions(at url: URL) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        return try #require(
            (attributes[.posixPermissions] as? NSNumber)?.intValue
        ) & 0o777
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

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    var value: Int {
        lock.withLock { count }
    }

    func increment() {
        lock.withLock {
            count += 1
        }
    }
}

private final class LockedOutcomeCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var acceptedCount = 0
    private var duplicateCount = 0
    private var errorCount = 0

    var accepted: Int {
        lock.withLock { acceptedCount }
    }

    var duplicates: Int {
        lock.withLock { duplicateCount }
    }

    var errors: Int {
        lock.withLock { errorCount }
    }

    func record(_ result: PersonalAttemptResult) {
        lock.withLock {
            switch result {
            case .accepted:
                acceptedCount += 1
            case .duplicate:
                duplicateCount += 1
            case .claimedButNotConfigured, .rejected, .resultUnknown:
                errorCount += 1
            }
        }
    }

    func recordError() {
        lock.withLock {
            errorCount += 1
        }
    }
}

private extension Collection {
    var only: Element? {
        count == 1 ? first : nil
    }
}
