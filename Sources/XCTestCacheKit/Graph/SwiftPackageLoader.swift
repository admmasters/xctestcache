import Foundation

/// A Swift package manifest, as reported by `swift package dump-package`.
///
/// `dump-package` evaluates the manifest without resolving remote dependencies,
/// so it is fast and works offline.
public struct PackageManifest: Sendable {
    public enum Dependency: Sendable {
        case local(identity: String, name: String?, path: String)
        case remote(identity: String, name: String?)
    }

    public enum TargetDependency: Sendable, Equatable {
        case byName(String)
        case target(String)
        case product(name: String, package: String?)
    }

    public struct Target: Sendable {
        public let name: String
        public let type: String
        public let path: String?
        public let dependencies: [TargetDependency]
    }

    public struct Product: Sendable {
        public let name: String
        public let targets: [String]
    }

    public let name: String
    public let dependencies: [Dependency]
    public let targets: [Target]
    public let products: [Product]
}

extension PackageManifest {
    struct ParseError: Error, CustomStringConvertible {
        let description: String
    }

    /// Parses `dump-package` JSON. Kept separate from the process call so it can be tested.
    public static func parse(_ data: Data) throws -> PackageManifest {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let name = root["name"] as? String else {
            throw ParseError(description: "dump-package output has no package name")
        }

        var deps: [Dependency] = []
        for entry in root["dependencies"] as? [[String: Any]] ?? [] {
            if let fs = (entry["fileSystem"] as? [[String: Any]])?.first,
               let identity = fs["identity"] as? String,
               let path = fs["path"] as? String {
                deps.append(.local(identity: identity, name: fs["nameForTargetDependencyResolutionOnly"] as? String, path: path))
            } else if let sc = (entry["sourceControl"] as? [[String: Any]])?.first,
                      let identity = sc["identity"] as? String {
                // A source-control dependency can still point at a local checkout.
                if let location = sc["location"] as? [String: Any],
                   let local = (location["local"] as? [String])?.first {
                    deps.append(.local(identity: identity, name: sc["nameForTargetDependencyResolutionOnly"] as? String, path: local))
                } else {
                    deps.append(.remote(identity: identity, name: sc["nameForTargetDependencyResolutionOnly"] as? String))
                }
            } else if let reg = (entry["registry"] as? [[String: Any]])?.first,
                      let identity = reg["identity"] as? String {
                deps.append(.remote(identity: identity, name: nil))
            }
        }

        var targets: [Target] = []
        for t in root["targets"] as? [[String: Any]] ?? [] {
            guard let tName = t["name"] as? String else { continue }
            var tDeps: [TargetDependency] = []
            for d in t["dependencies"] as? [[String: Any]] ?? [] {
                if let v = d["byName"] as? [Any], let n = v.first as? String {
                    tDeps.append(.byName(n))
                } else if let v = d["target"] as? [Any], let n = v.first as? String {
                    tDeps.append(.target(n))
                } else if let v = d["product"] as? [Any], let n = v.first as? String {
                    tDeps.append(.product(name: n, package: v.count > 1 ? v[1] as? String : nil))
                }
            }
            // A build-tool plugin generates code into the target, so it's a dependency. With no
            // package it's found as a by-name dependency is: a target here, else a product.
            for usage in t["pluginUsages"] as? [[String: Any]] ?? [] {
                guard let v = usage["plugin"] as? [Any], let n = v.first as? String else { continue }
                if let package = v.count > 1 ? v[1] as? String : nil {
                    tDeps.append(.product(name: n, package: package))
                } else {
                    tDeps.append(.byName(n))
                }
            }
            targets.append(Target(name: tName, type: t["type"] as? String ?? "regular", path: t["path"] as? String, dependencies: tDeps))
        }

        let products = (root["products"] as? [[String: Any]] ?? []).compactMap { p -> Product? in
            guard let n = p["name"] as? String else { return nil }
            return Product(name: n, targets: p["targets"] as? [String] ?? [])
        }

        return PackageManifest(name: name, dependencies: deps, targets: targets, products: products)
    }
}

/// A local package and where it lives.
public struct LoadedPackage: Sendable {
    /// Absolute, standardised directory.
    public let directory: URL
    public let manifest: PackageManifest

    /// SwiftPM's identity for a local package: its directory name, lowercased.
    public var identity: String { directory.lastPathComponent.lowercased() }
}

public enum SwiftPackageLoader {
    /// Loads the packages in `roots` and every local package they depend on, transitively.
    public static func load(roots: [URL]) throws -> [LoadedPackage] {
        var loaded: [URL: LoadedPackage] = [:]
        var frontier = Set(roots.map(standardise))
        while !frontier.isEmpty {
            let batch = Array(frontier)
            frontier = []
            let results = try dumpAll(batch)
            for package in results {
                loaded[package.directory] = package
                for case let .local(_, _, path) in package.manifest.dependencies {
                    let dep = standardise(URL(fileURLWithPath: path, relativeTo: package.directory))
                    // SwiftPM dedupes local packages by identity, so a dependency path that
                    // doesn't exist can be harmless when another package reaches the same
                    // package by a valid path. Skip it rather than failing the whole load.
                    guard FileManager.default.fileExists(atPath: dep.appendingPathComponent("Package.swift").path) else { continue }
                    if loaded[dep] == nil, !batch.contains(dep) { frontier.insert(dep) }
                }
            }
        }
        return loaded.values.sorted { $0.directory.path < $1.directory.path }
    }

    static func standardise(_ url: URL) -> URL {
        url.absoluteURL.standardizedFileURL.resolvingSymlinksInPath()
    }

    private static func dumpAll(_ dirs: [URL]) throws -> [LoadedPackage] {
        let results = Locked<[Result<LoadedPackage, Error>]>([])
        DispatchQueue.concurrentPerform(iterations: dirs.count) { i in
            let dir = dirs[i]
            let result = Result {
                let json = try Shell.run(["swift", "package", "dump-package"], in: dir)
                return LoadedPackage(directory: dir, manifest: try PackageManifest.parse(Data(json.utf8)))
            }
            results.mutate { $0.append(result) }
        }
        return try results.value.map { try $0.get() }
    }
}

final class Locked<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Value
    init(_ value: Value) { _value = value }
    var value: Value { lock.withLock { _value } }
    func mutate(_ body: (inout Value) -> Void) { lock.withLock { body(&_value) } }
}
