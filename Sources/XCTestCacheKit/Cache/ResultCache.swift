import Foundation

/// A recorded pass for one test target under one cache key.
public struct CacheEntry: Sendable, Codable, Equatable {
    public let key: String
    public let target: TargetID
    /// Tests that failed before passing on retry.
    public let flakyTests: [String]
    public let testCount: Int
    public let durationSeconds: Double
    public let xcodeBuild: String
    public let destination: String
    public let commit: String
    public let dirty: Bool
    public let recordedAt: Date
    public let toolVersion: String

    public init(
        key: String, target: TargetID, flakyTests: [String], testCount: Int, durationSeconds: Double,
        xcodeBuild: String, destination: String, commit: String, dirty: Bool, recordedAt: Date,
        toolVersion: String = XCTestCacheVersion.current
    ) {
        self.key = key
        self.target = target
        self.flakyTests = flakyTests
        self.testCount = testCount
        self.durationSeconds = durationSeconds
        self.xcodeBuild = xcodeBuild
        self.destination = destination
        self.commit = commit
        self.dirty = dirty
        self.recordedAt = recordedAt
        self.toolVersion = toolVersion
    }
}

/// Stores passes. Failures are never recorded.
public protocol ResultCache {
    func get(_ key: String) throws -> CacheEntry?
    func put(_ entry: CacheEntry) throws
}

public enum CachePaths {
    /// `$XCTESTCACHE_DIR`, or `~/Library/Caches/xctestcache`.
    public static var base: URL {
        if let env = ProcessInfo.processInfo.environment["XCTESTCACHE_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: env)
        }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("xctestcache")
    }
}

/// One JSON file per key under a directory, by default
/// `~/Library/Caches/xctestcache/v1/results`. Override with `XCTESTCACHE_DIR`.
public struct LocalCache: ResultCache {
    public let directory: URL

    public init(directory: URL? = nil) {
        self.directory = directory ?? CachePaths.base.appendingPathComponent("v1/results")
    }

    public func get(_ key: String) throws -> CacheEntry? {
        let url = file(key)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try Self.decoder.decode(CacheEntry.self, from: Data(contentsOf: url))
    }

    public func put(_ entry: CacheEntry) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // Write then rename so a concurrent reader never sees a partial file.
        let tmp = directory.appendingPathComponent(".\(entry.key).\(UUID().uuidString)")
        try Self.encoder.encode(entry).write(to: tmp)
        if rename(tmp.path, file(entry.key).path) != 0 {
            try? FileManager.default.removeItem(at: tmp)
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: file(entry.key).path])
        }
    }

    private func file(_ key: String) -> URL { directory.appendingPathComponent("\(key).json") }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys]
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }()
}
