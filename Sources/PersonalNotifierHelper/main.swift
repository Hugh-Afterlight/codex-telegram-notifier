import Darwin
import Foundation
import TaskMonitorCore

private let neutralHookOutput = Data("{}\n".utf8)
private let maximumCredentialInputBytes = PersonalKeychainStore.maximumCredentialBytes + 2
private let testMessage = """
Telegram Notifier 测试消息

这是一条配置测试，不包含 Codex 或 Claude Code 的任务内容。
"""

private enum HelperError: Error {
    case inputTooLarge
    case invalidInput
    case missingHomeDirectory
}

private struct CommandResult {
    let output: String
    let exitCode: Int32
}

private func readBoundedStandardInput(maximumBytes: Int) throws -> Data {
    var input = Data()

    while true {
        let remaining = maximumBytes + 1 - input.count
        let requestSize = min(64 * 1_024, remaining)
        guard requestSize > 0 else {
            break
        }

        guard let chunk = try FileHandle.standardInput.read(upToCount: requestSize),
              !chunk.isEmpty else {
            return input
        }
        input.append(chunk)

        if input.count > maximumBytes {
            while let remainder = try FileHandle.standardInput.read(upToCount: 64 * 1_024),
                  !remainder.isEmpty {
                // Drain without retaining over-limit input.
            }
            throw HelperError.inputTooLarge
        }
    }

    return input
}

private func readCredentialValue() throws -> String {
    var data = try readBoundedStandardInput(
        maximumBytes: maximumCredentialInputBytes
    )

    while data.last == 0x0A || data.last == 0x0D {
        data.removeLast()
    }

    guard !data.isEmpty,
          data.count <= PersonalKeychainStore.maximumCredentialBytes,
          let value = String(data: data, encoding: .utf8) else {
        throw HelperError.invalidInput
    }
    return value
}

private func personalStateDirectory() throws -> URL {
    guard let home = ProcessInfo.processInfo.environment["HOME"],
          home.hasPrefix("/"),
          !home.contains("\n"),
          !home.contains("\r") else {
        throw HelperError.missingHomeDirectory
    }

    return URL(fileURLWithPath: home, isDirectory: true)
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Application Support", isDirectory: true)
        .appendingPathComponent("Codex Telegram Notifier", isDirectory: true)
        .appendingPathComponent("v0-personal", isDirectory: true)
}

private func attemptsDirectory() throws -> URL {
    try personalStateDirectory()
        .appendingPathComponent("attempts", isDirectory: true)
}

// A missing, oversized or unreadable label is not an error: the notification
// simply falls back to naming the host only.
private func deviceLabel() -> String? {
    guard let file = try? personalStateDirectory()
        .appendingPathComponent("install-state", isDirectory: true)
        .appendingPathComponent("device-label"),
        let handle = try? FileHandle(forReadingFrom: file) else {
        return nil
    }
    defer { try? handle.close() }

    guard let data = try? handle.read(
        upToCount: PersonalNotifier.maximumDeviceLabelBytes + 1
    ) else {
        return nil
    }
    return String(data: data, encoding: .utf8)
}

private func runHook() {
    defer {
        try? FileHandle.standardOutput.write(contentsOf: neutralHookOutput)
    }

    do {
        let input = try readBoundedStandardInput(
            maximumBytes: PersonalNotifier.maximumInputBytes
        )
        if let action = PersonalNotifier().makeAction(
            from: input,
            deviceLabel: deviceLabel()
        ) {
            let runner = PersonalNotificationRunner(
                ledger: PersonalAttemptLedger(directory: try attemptsDirectory()),
                credentialSource: PersonalKeychainStore(),
                deliveryClient: PersonalTelegramClient()
            )
            _ = try runner.run(action)
        }
    } catch {
        // Hook failures stay silent and neutral. Never log input, paths or errors.
    }
}

private func importCredential(_ arguments: ArraySlice<String>) -> CommandResult {
    guard arguments.count == 1,
          let argument = arguments.first,
          let kind = PersonalCredentialKind(rawValue: argument),
          let value = try? readCredentialValue() else {
        return CommandResult(output: "unavailable", exitCode: 1)
    }

    switch PersonalKeychainStore().store(value, for: kind) {
    case .stored:
        return CommandResult(output: "stored", exitCode: 0)
    case .invalid, .unavailable:
        return CommandResult(output: "unavailable", exitCode: 1)
    }
}

private func checkConfiguration(_ arguments: ArraySlice<String>) -> CommandResult {
    guard arguments.isEmpty else {
        return CommandResult(output: "unavailable", exitCode: 2)
    }

    switch PersonalKeychainStore().configurationStatus() {
    case .configured:
        return CommandResult(output: "configured", exitCode: 0)
    case .missing:
        return CommandResult(output: "missing", exitCode: 1)
    case .unavailable:
        return CommandResult(output: "unavailable", exitCode: 2)
    }
}

private func sendTestMessage(_ arguments: ArraySlice<String>) -> CommandResult {
    guard arguments.isEmpty else {
        return CommandResult(output: "local_failure", exitCode: 1)
    }

    let store = PersonalKeychainStore()
    switch store.configurationStatus() {
    case .missing:
        return CommandResult(output: "not_configured", exitCode: 1)
    case .unavailable:
        return CommandResult(output: "local_failure", exitCode: 1)
    case .configured:
        break
    }

    guard let credentials = store.loadCredentials(),
          credentials.isValidForTelegram else {
        return CommandResult(output: "local_failure", exitCode: 1)
    }

    switch PersonalTelegramClient().send(
        message: testMessage,
        credentials: credentials
    ) {
    case .accepted:
        return CommandResult(output: "accepted", exitCode: 0)
    case .rejected:
        return CommandResult(output: "rejected", exitCode: 1)
    case .timedOut, .resultUnknown:
        return CommandResult(output: "result_unknown", exitCode: 1)
    }
}

private func deleteCredentials(_ arguments: ArraySlice<String>) -> CommandResult {
    guard arguments.isEmpty else {
        return CommandResult(output: "unavailable", exitCode: 1)
    }

    switch PersonalKeychainStore().deleteCredentials() {
    case .deleted:
        return CommandResult(output: "deleted", exitCode: 0)
    case .unavailable:
        return CommandResult(output: "unavailable", exitCode: 1)
    }
}

private func runCommand(_ arguments: [String]) -> CommandResult {
    guard let command = arguments.first else {
        return CommandResult(output: "local_failure", exitCode: 1)
    }

    let remaining = arguments.dropFirst()
    switch command {
    case "credential-import":
        return importCredential(remaining)
    case "check":
        return checkConfiguration(remaining)
    case "test":
        return sendTestMessage(remaining)
    case "delete-credentials":
        return deleteCredentials(remaining)
    default:
        return CommandResult(output: "local_failure", exitCode: 1)
    }
}

let arguments = Array(CommandLine.arguments.dropFirst())
if arguments.isEmpty {
    runHook()
    Darwin.exit(0)
}

private let result = runCommand(arguments)
try? FileHandle.standardOutput.write(
    contentsOf: Data("\(result.output)\n".utf8)
)
Darwin.exit(result.exitCode)
