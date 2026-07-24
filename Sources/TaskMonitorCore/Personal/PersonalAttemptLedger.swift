import Darwin
import Foundation

public enum PersonalAttemptLedgerError: Error {
    case invalidAttemptKey
    case unsafeDirectory
    case couldNotOpenDirectory
    case couldNotCreateMarker
    case couldNotWriteMarker
}

public struct PersonalAttemptLedger: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    public func claim(_ action: PersonalNotificationAction) throws -> Bool {
        guard Self.isValidAttemptKey(action.attemptKey) else {
            throw PersonalAttemptLedgerError.invalidAttemptKey
        }

        try prepareDirectory()

        let directoryDescriptor = directory.path.withCString {
            Darwin.open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        }
        guard directoryDescriptor >= 0 else {
            throw PersonalAttemptLedgerError.couldNotOpenDirectory
        }
        defer {
            Darwin.close(directoryDescriptor)
        }

        guard Self.isSafeDirectoryDescriptor(directoryDescriptor) else {
            throw PersonalAttemptLedgerError.unsafeDirectory
        }

        let markerName = "attempt-\(action.attemptKey).json"
        let markerDescriptor = markerName.withCString {
            Darwin.openat(
                directoryDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC,
                S_IRUSR | S_IWUSR
            )
        }

        if markerDescriptor < 0 {
            if errno == EEXIST {
                return false
            }
            throw PersonalAttemptLedgerError.couldNotCreateMarker
        }
        defer {
            Darwin.close(markerDescriptor)
        }

        guard Darwin.fchmod(markerDescriptor, S_IRUSR | S_IWUSR) == 0 else {
            throw PersonalAttemptLedgerError.couldNotWriteMarker
        }

        let milliseconds = Int64((action.observedAt.timeIntervalSince1970 * 1_000).rounded())
        let marker = Data(
            """
            {"claimed_at_unix_milliseconds":\(milliseconds),"schema_version":1}

            """.utf8
        )

        try Self.writeAll(marker, to: markerDescriptor)
        guard Darwin.fsync(markerDescriptor) == 0 else {
            throw PersonalAttemptLedgerError.couldNotWriteMarker
        }

        return true
    }

    private func prepareDirectory() throws {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false

        if fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory) {
            guard isDirectory.boolValue else {
                throw PersonalAttemptLedgerError.unsafeDirectory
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
                throw PersonalAttemptLedgerError.unsafeDirectory
            }
        }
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

    private static func isValidAttemptKey(_ key: String) -> Bool {
        key.utf8.count == 64 && key.utf8.allSatisfy {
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
                    throw PersonalAttemptLedgerError.couldNotWriteMarker
                }
                written += result
            }
        }
    }
}
