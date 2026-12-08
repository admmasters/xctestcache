import Foundation

/// A concrete simulator to run on. Resolving the destination up front pins the
/// exact device and OS build, which go into every cache key.
public struct ResolvedDestination: Sendable, Equatable, Codable {
    public let udid: String
    public let name: String
    public let deviceType: String
    public let platform: String
    public let osVersion: String
    public let osBuild: String

    /// The argument to pass to `xcodebuild -destination`.
    public var xcodebuildArgument: String { "id=\(udid)" }

    /// Stable across machines: device type and OS build, not the UDID.
    public var hashInput: String { "\(platform)|\(deviceType)|\(osVersion)|\(osBuild)" }

    public var description: String { "\(name) (\(platform) \(osVersion), \(osBuild))" }
}

public enum DestinationResolver {
    public struct ResolveError: Error, CustomStringConvertible {
        public let description: String
    }

    /// Resolves an `xcodebuild -destination` style string such as
    /// `platform=iOS Simulator,name=iPhone 17e,OS=latest` or `id=<udid>`.
    public static func resolve(_ spec: String) throws -> ResolvedDestination {
        let fields = parse(spec)
        let devices = try Shell.run(["xcrun", "simctl", "list", "devices", "available", "--json"], in: URL(fileURLWithPath: "/"))
        let runtimes = try Shell.run(["xcrun", "simctl", "list", "runtimes", "--json"], in: URL(fileURLWithPath: "/"))
        return try resolve(fields: fields, devicesJSON: Data(devices.utf8), runtimesJSON: Data(runtimes.utf8))
    }

    static func parse(_ spec: String) -> [String: String] {
        var fields: [String: String] = [:]
        for part in spec.split(separator: ",") {
            let kv = part.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { fields[kv[0]] = kv[1] }
        }
        return fields
    }

    static func resolve(fields: [String: String], devicesJSON: Data, runtimesJSON: Data) throws -> ResolvedDestination {
        struct Runtime { let identifier, platform, version, build: String }
        struct Device { let udid, name, deviceType: String; let runtime: Runtime }

        let runtimesRoot = try JSONSerialization.jsonObject(with: runtimesJSON) as? [String: Any] ?? [:]
        var runtimes: [String: Runtime] = [:]
        for r in runtimesRoot["runtimes"] as? [[String: Any]] ?? [] {
            guard let id = r["identifier"] as? String, r["isAvailable"] as? Bool ?? true else { continue }
            runtimes[id] = Runtime(
                identifier: id,
                platform: r["platform"] as? String ?? "iOS",
                version: r["version"] as? String ?? "?",
                build: r["buildversion"] as? String ?? "?"
            )
        }

        let devicesRoot = try JSONSerialization.jsonObject(with: devicesJSON) as? [String: Any] ?? [:]
        var devices: [Device] = []
        for (runtimeID, list) in devicesRoot["devices"] as? [String: [[String: Any]]] ?? [:] {
            guard let runtime = runtimes[runtimeID] else { continue }
            for d in list {
                guard let udid = d["udid"] as? String, let name = d["name"] as? String else { continue }
                devices.append(Device(udid: udid, name: name, deviceType: d["deviceTypeIdentifier"] as? String ?? name, runtime: runtime))
            }
        }

        var candidates = devices
        if let id = fields["id"] {
            candidates = candidates.filter { $0.udid == id }
        } else {
            let platform = (fields["platform"] ?? "iOS Simulator").replacingOccurrences(of: " Simulator", with: "")
            candidates = candidates.filter { $0.runtime.platform == platform }
            if let name = fields["name"] { candidates = candidates.filter { $0.name == name } }
            if let os = fields["OS"], os != "latest" { candidates = candidates.filter { $0.runtime.version == os } }
        }
        // Newest OS first, then name for determinism.
        candidates.sort {
            ($0.runtime.version.compare($1.runtime.version, options: .numeric) == .orderedDescending)
                || ($0.runtime.version == $1.runtime.version && $0.udid < $1.udid)
        }
        guard let device = candidates.first else {
            throw ResolveError(description: "No available simulator matches destination \(fields.map { "\($0)=\($1)" }.sorted().joined(separator: ","))")
        }
        return ResolvedDestination(
            udid: device.udid,
            name: device.name,
            deviceType: device.deviceType,
            platform: device.runtime.platform + " Simulator",
            osVersion: device.runtime.version,
            osBuild: device.runtime.build
        )
    }
}
