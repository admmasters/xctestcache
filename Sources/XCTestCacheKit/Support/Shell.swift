import Foundation

public struct ShellError: Error, CustomStringConvertible {
    public let command: [String]
    public let status: Int32
    public let stderr: String

    public var description: String {
        "`\(command.joined(separator: " "))` exited with \(status): \(stderr.trimmingCharacters(in: .whitespacesAndNewlines))"
    }
}

public enum Shell {
    /// Runs a command and returns stdout. Throws if it exits non-zero.
    @discardableResult
    public static func run(_ arguments: [String], in directory: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = arguments
        process.currentDirectoryURL = directory
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        // Read both pipes before waiting so a full pipe buffer can't deadlock.
        let errData = ReadBox()
        let errThread = Thread { errData.data = err.fileHandleForReading.readDataToEndOfFile() }
        errThread.start()
        let outData = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        while !errData.done { usleep(1000) }
        let stdout = String(decoding: outData, as: UTF8.self)
        guard process.terminationStatus == 0 else {
            throw ShellError(
                command: arguments,
                status: process.terminationStatus,
                stderr: String(decoding: errData.data ?? Data(), as: UTF8.self)
            )
        }
        return stdout
    }

    /// Runs a shell command line through `/bin/sh -c`, inheriting stdout/stderr.
    public static func runLine(_ line: String, in directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", line]
        process.currentDirectoryURL = directory
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ShellError(command: ["sh", "-c", line], status: process.terminationStatus, stderr: "")
        }
    }
}

private final class ReadBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _data: Data?
    var data: Data? {
        get { lock.withLock { _data } }
        set { lock.withLock { _data = newValue } }
    }
    var done: Bool { data != nil }
}
