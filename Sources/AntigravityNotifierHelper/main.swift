import Darwin
import Foundation
import TaskMonitorCore

private let neutralHookOutput = Data("{}\n".utf8)
private let maximumCredentialInputBytes = PersonalKeychainStore.maximumCredentialBytes + 2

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

private func stateRootURL() throws -> URL {
    guard let home = ProcessInfo.processInfo.environment["HOME"],
          home.hasPrefix("/"),
          !home.contains("\n"),
          !home.contains("\r") else {
        throw HelperError.missingHomeDirectory
    }

    return URL(fileURLWithPath: home, isDirectory: true)
        .appendingPathComponent("Library", isDirectory: true)
        .appendingPathComponent("Application Support", isDirectory: true)
        .appendingPathComponent("Antigravity Telegram Notifier", isDirectory: true)
        .appendingPathComponent("v0-personal", isDirectory: true)
}

private func readDeviceLabel() -> String {
    guard let stateRoot = try? stateRootURL() else {
        return AntigravityNotifier.fallbackDeviceLabel
    }

    let labelURL = stateRoot
        .appendingPathComponent("install-state", isDirectory: true)
        .appendingPathComponent("device-label", isDirectory: false)
    let descriptor = labelURL.path.withCString {
        Darwin.open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
    }
    guard descriptor >= 0 else {
        return AntigravityNotifier.fallbackDeviceLabel
    }
    defer {
        Darwin.close(descriptor)
    }

    var status = stat()
    guard Darwin.fstat(descriptor, &status) == 0,
          (status.st_mode & S_IFMT) == S_IFREG,
          (status.st_mode & 0o777) == 0o600,
          status.st_uid == Darwin.getuid(),
          status.st_size > 0,
          status.st_size <= 128 else {
        return AntigravityNotifier.fallbackDeviceLabel
    }

    var buffer = [UInt8](repeating: 0, count: Int(status.st_size))
    let readBytes = buffer.withUnsafeMutableBytes { rawBuffer in
        Darwin.read(descriptor, rawBuffer.baseAddress, rawBuffer.count)
    }
    guard readBytes > 0,
          let text = String(bytes: buffer.prefix(readBytes), encoding: .utf8) else {
        return AntigravityNotifier.fallbackDeviceLabel
    }
    return AntigravityNotifier.safeDeviceLabel(text)
}

private func runHook() {
    defer {
        try? FileHandle.standardOutput.write(contentsOf: neutralHookOutput)
    }

    do {
        let input = try readBoundedStandardInput(
            maximumBytes: AntigravityNotifier.maximumInputBytes
        )
        let root = try stateRootURL()
        let notifier = AntigravityNotifier(
            stateStore: AntigravityConversationStateStore(
                directory: root.appendingPathComponent("conversations", isDirectory: true)
            ),
            deviceLabel: readDeviceLabel()
        )
        if let action = try notifier.processEvent(from: input) {
            let runner = PersonalNotificationRunner(
                ledger: PersonalAttemptLedger(
                    directory: root.appendingPathComponent("attempts", isDirectory: true)
                ),
                credentialSource: PersonalKeychainStore(
                    service: AntigravityNotifier.keychainService
                ),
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

    let store = PersonalKeychainStore(service: AntigravityNotifier.keychainService)
    switch store.store(value, for: kind) {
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

    let store = PersonalKeychainStore(service: AntigravityNotifier.keychainService)
    switch store.configurationStatus() {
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

    let store = PersonalKeychainStore(service: AntigravityNotifier.keychainService)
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

    let deviceLabel = readDeviceLabel()
    let testMessage = """
    Antigravity Telegram Notifier 测试消息

    设备：\(deviceLabel)
    这是一条配置测试，不包含 Antigravity 任务内容。
    """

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

    let store = PersonalKeychainStore(service: AntigravityNotifier.keychainService)
    switch store.deleteCredentials() {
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
