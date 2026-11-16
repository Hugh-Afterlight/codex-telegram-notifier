import Darwin
import Foundation

public enum AntigravityConversationRole: String, Codable, Equatable, Sendable {
    case root
    case subagent
}

public struct AntigravityConversationState: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public var role: AntigravityConversationRole?
    public var sawSessionStart: Bool
    public var turnStartSteps: Int?

    public init(
        schemaVersion: Int = 1,
        role: AntigravityConversationRole? = nil,
        sawSessionStart: Bool = false,
        turnStartSteps: Int? = nil
    ) {
        self.schemaVersion = schemaVersion
        self.role = role
        self.sawSessionStart = sawSessionStart
        self.turnStartSteps = turnStartSteps
    }
}

public enum AntigravityStateStoreError: Error {
    case invalidConversationHash
    case unsafeDirectory
    case couldNotOpenDirectory
    case couldNotWriteState
}

public struct AntigravityConversationStateStore: Sendable {
    public static let maximumStateBytes = 16 * 1_024
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func load(conversationHash: String) throws -> AntigravityConversationState? {
        guard Self.isValidHexHash(conversationHash) else {
            throw AntigravityStateStoreError.invalidConversationHash
        }

        let directoryDescriptor = try openExistingSafeDirectory()
        guard let directoryDescriptor else {
            return nil
        }
        defer {
            Darwin.close(directoryDescriptor)
        }

        let fileName = "conv-\(conversationHash).json"
        let fileDescriptor = fileName.withCString {
            Darwin.openat(
                directoryDescriptor,
                $0,
                O_RDONLY | O_NOFOLLOW | O_CLOEXEC
            )
        }
        guard fileDescriptor >= 0 else {
            if errno == ENOENT {
                return nil
            }
            return nil
        }
        defer {
            Darwin.close(fileDescriptor)
        }

        guard Self.isSafeRegularFileDescriptor(fileDescriptor) else {
            return nil
        }

        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 4_096)
        while buffer.count <= Self.maximumStateBytes {
            let bytesRead = chunk.withUnsafeMutableBytes { rawBuffer in
                Darwin.read(fileDescriptor, rawBuffer.baseAddress, rawBuffer.count)
            }
            if bytesRead < 0 {
                return nil
            }
            if bytesRead == 0 {
                break
            }
            buffer.append(chunk, count: bytesRead)
        }

        guard !buffer.isEmpty,
              buffer.count <= Self.maximumStateBytes,
              let state = try? JSONDecoder().decode(AntigravityConversationState.self, from: buffer),
              state.schemaVersion == 1 else {
            return nil
        }
        return state
    }

    public func save(
        _ state: AntigravityConversationState,
        forConversationHash conversationHash: String
    ) throws {
        guard Self.isValidHexHash(conversationHash) else {
            throw AntigravityStateStoreError.invalidConversationHash
        }

        try prepareDirectory()

        let directoryDescriptor = directory.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            throw AntigravityStateStoreError.couldNotOpenDirectory
        }
        defer {
            Darwin.close(directoryDescriptor)
        }

        guard Self.isSafeDirectoryDescriptor(directoryDescriptor) else {
            throw AntigravityStateStoreError.unsafeDirectory
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let payload = try encoder.encode(state) + Data("\n".utf8)
        let targetName = "conv-\(conversationHash).json"
        let temporaryName = ".conv-\(conversationHash).tmp.\(UUID().uuidString)"

        let tempDescriptor = temporaryName.withCString {
            Darwin.openat(
                directoryDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }
        guard tempDescriptor >= 0 else {
            throw AntigravityStateStoreError.couldNotWriteState
        }

        var moved = false
        defer {
            Darwin.close(tempDescriptor)
            if !moved {
                temporaryName.withCString {
                    _ = Darwin.unlinkat(directoryDescriptor, $0, 0)
                }
            }
        }

        guard Darwin.fchmod(tempDescriptor, S_IRUSR | S_IWUSR) == 0 else {
            throw AntigravityStateStoreError.couldNotWriteState
        }
        try Self.writeAll(payload, to: tempDescriptor)
        guard Darwin.fsync(tempDescriptor) == 0 else {
            throw AntigravityStateStoreError.couldNotWriteState
        }

        let renameResult = temporaryName.withCString { src in
            targetName.withCString { dst in
                Darwin.renameat(directoryDescriptor, src, directoryDescriptor, dst)
            }
        }
        guard renameResult == 0 else {
            throw AntigravityStateStoreError.couldNotWriteState
        }
        moved = true
    }

    private func prepareDirectory() throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false

        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw AntigravityStateStoreError.unsafeDirectory
            }
        } else {
            do {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try fileManager.setAttributes(
                    [.posixPermissions: 0o700],
                    ofItemAtPath: directory.path
                )
            } catch {
                throw AntigravityStateStoreError.unsafeDirectory
            }
        }
    }

    private func openExistingSafeDirectory() throws -> Int32? {
        let descriptor = directory.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard descriptor >= 0 else {
            if errno == ENOENT {
                return nil
            }
            throw AntigravityStateStoreError.couldNotOpenDirectory
        }
        guard Self.isSafeDirectoryDescriptor(descriptor) else {
            Darwin.close(descriptor)
            throw AntigravityStateStoreError.unsafeDirectory
        }
        return descriptor
    }

    private static func isSafeDirectoryDescriptor(_ descriptor: Int32) -> Bool {
        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0 else {
            return false
        }

        let fileType = status.st_mode & S_IFMT
        let permissions = status.st_mode & 0o777
        return fileType == S_IFDIR
            && permissions == 0o700
            && status.st_uid == Darwin.getuid()
    }

    private static func isSafeRegularFileDescriptor(_ descriptor: Int32) -> Bool {
        var status = stat()
        guard Darwin.fstat(descriptor, &status) == 0 else {
            return false
        }

        let fileType = status.st_mode & S_IFMT
        let permissions = status.st_mode & 0o777
        return fileType == S_IFREG
            && permissions == 0o600
            && status.st_uid == Darwin.getuid()
    }

    private static func isValidHexHash(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy {
            ($0 >= Character("0").asciiValue! && $0 <= Character("9").asciiValue!)
                || ($0 >= Character("a").asciiValue! && $0 <= Character("f").asciiValue!)
        }
    }

    private static func writeAll(_ data: Data, to descriptor: Int32) throws {
        try data.withUnsafeBytes { rawBuffer in
            guard let baseAddress = rawBuffer.baseAddress else {
                return
            }

            var written = 0
            while written < rawBuffer.count {
                let result = Darwin.write(
                    descriptor,
                    baseAddress.advanced(by: written),
                    rawBuffer.count - written
                )
                guard result > 0 else {
                    throw AntigravityStateStoreError.couldNotWriteState
                }
                written += result
            }
        }
    }
}

public struct AntigravityNotifier: Sendable {
    public static let keychainService = "com.hugh.antigravity-telegram-notifier.v0-personal"
    public static let maximumInputBytes = PersonalNotifier.maximumInputBytes
    public static let fallbackProjectName = PersonalNotifier.fallbackProjectName
    public static let fallbackDeviceLabel = "Mac"

    private static let maximumDeviceLabelCharacters = 32

    private let stateStore: AntigravityConversationStateStore
    private let deviceLabel: String

    public init(
        stateStore: AntigravityConversationStateStore,
        deviceLabel: String = AntigravityNotifier.fallbackDeviceLabel
    ) {
        self.stateStore = stateStore
        self.deviceLabel = Self.safeDeviceLabel(deviceLabel)
    }

    public func processEvent(
        from input: Data,
        observedAt: Date = Date(),
        timeZone: TimeZone = .current
    ) throws -> PersonalNotificationAction? {
        guard !input.isEmpty, input.count <= Self.maximumInputBytes else {
            return nil
        }

        guard let header = try? JSONDecoder().decode(HookEventHeader.self, from: input),
              PersonalNotifier.isValidIdentity(header.conversationId) else {
            return nil
        }

        let conversationHash = PersonalNotifier.sha256Hex(
            domain: "antigravity-conversation-v1",
            components: [header.conversationId]
        )

        switch header.hookEventName {
        case "SessionStart":
            let state = AntigravityConversationState(
                schemaVersion: 1,
                role: nil,
                sawSessionStart: true,
                turnStartSteps: nil
            )
            try stateStore.save(state, forConversationHash: conversationHash)
            return nil

        case "PreInvocation":
            guard let pre = try? JSONDecoder().decode(PreInvocationInput.self, from: input),
                  pre.invocationNum >= 0,
                  pre.initialNumSteps >= 0 else {
                return nil
            }

            var state = (try stateStore.load(conversationHash: conversationHash))
                ?? AntigravityConversationState(
                    schemaVersion: 1,
                    role: nil,
                    sawSessionStart: false,
                    turnStartSteps: nil
                )

            // Observed on Antigravity 2.32.1: user root conversations begin at
            // initialNumSteps >= 1 (Step 0 is user input), whereas subagents begin at 0.
            if state.role == nil, pre.invocationNum == 0 {
                state.role = pre.initialNumSteps == 0 ? .subagent : .root
            }

            if pre.invocationNum == 0 || state.turnStartSteps == nil {
                state.turnStartSteps = pre.initialNumSteps
            }

            try stateStore.save(state, forConversationHash: conversationHash)
            return nil

        case "Stop":
            guard let stop = try? JSONDecoder().decode(StopEventInput.self, from: input),
                  stop.terminationReason == "NO_TOOL_CALL",
                  stop.fullyIdle == true,
                  stop.continuationActive == false else {
                return nil
            }

            guard let state = try stateStore.load(conversationHash: conversationHash),
                  state.role == .root,
                  let turnStartSteps = state.turnStartSteps else {
                return nil
            }

            let projectName = Self.safeProjectName(
                workspacePaths: stop.workspacePaths,
                cwd: stop.cwd
            )
            let attemptKey = PersonalNotifier.sha256Hex(
                domain: "antigravity-personal-round-v1",
                components: [header.conversationId, String(turnStartSteps)]
            )
            let timestamp = PersonalNotifier.timestamp(observedAt, timeZone: timeZone)
            let message = """
            Antigravity 本轮已结束

            项目：\(projectName)
            设备：\(deviceLabel)
            时间：\(timestamp)
            """

            return PersonalNotificationAction(
                source: .antigravity,
                attemptKey: attemptKey,
                projectName: projectName,
                message: message,
                observedAt: observedAt
            )

        default:
            return nil
        }
    }

    public static func safeDeviceLabel(_ raw: String?) -> String {
        guard let raw else {
            return fallbackDeviceLabel
        }

        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let disallowed = CharacterSet.controlCharacters.union(.newlines)

        guard !trimmed.isEmpty,
              trimmed.count <= maximumDeviceLabelCharacters,
              !trimmed.unicodeScalars.contains(where: { disallowed.contains($0) }) else {
            return fallbackDeviceLabel
        }

        return trimmed
    }

    private static func safeProjectName(
        workspacePaths: [String]?,
        cwd: String?
    ) -> String {
        if let workspacePaths {
            for path in workspacePaths {
                let candidate = PersonalNotifier.safeProjectName(from: path)
                if candidate != fallbackProjectName {
                    return candidate
                }
            }
        }
        return PersonalNotifier.safeProjectName(from: cwd)
    }
}

private struct HookEventHeader: Decodable {
    let hookEventName: String
    let conversationId: String
}

private struct PreInvocationInput: Decodable {
    let invocationNum: Int
    let initialNumSteps: Int
}

private struct StopEventInput: Decodable {
    let terminationReason: String
    let fullyIdle: Bool?
    let continuationActive: Bool?
    let workspacePaths: [String]?
    let cwd: String?
}
