import Foundation

/// Turns loaded packages into graph targets, and answers "which targets does
/// product X bring in?" for Xcode targets that depend on package products.
public struct PackageTargets {
    public let targets: [Target]
    private let packages: [LoadedPackage]
    private let paths: RepoPaths

    /// Files at the package root that affect every target in the package.
    static let manifestFiles = ["Package.swift", "Package.resolved"]

    public init(packages: [LoadedPackage], paths: RepoPaths) {
        self.packages = packages
        self.paths = paths
        var targets: [Target] = []
        for package in packages {
            let container = paths.relative(package.directory.path)
            for t in package.manifest.targets {
                var target = Target(
                    id: TargetID(container: container, name: t.name),
                    kind: Self.kind(t.type),
                    buildable: Buildable(blueprintID: t.name, buildableName: t.name, containerName: package.manifest.name)
                )
                let sole = package.manifest.targets.filter { $0.type == t.type }.count == 1
                let dir = Self.targetDirectory(t, in: package.directory, soleOfKind: sole)
                target.owned.insert(.directory(paths.relative(dir.path)))
                for file in Self.manifestFiles + Self.versionedManifests(in: package.directory) {
                    target.owned.insert(.file(Self.join(container, file)))
                }
                for dep in t.dependencies {
                    Self.resolve(dep, from: package, in: packages, paths: paths, into: &target)
                }
                targets.append(target)
            }
        }
        self.targets = targets
    }

    /// Targets for a product referenced by an Xcode target. When `packageDirectory`
    /// is nil (XcodeGen omits it for local packages, and XcodeProj doesn't expose it) every
    /// local package is searched, and if several vend a product of that name the target
    /// depends on all of them: it can't be told which one it uses, so a change in any reruns it.
    public func targets(forProduct product: String, packageDirectory: URL? = nil) -> [TargetID] {
        let candidates = packageDirectory.map { dir in
            packages.filter { $0.directory == SwiftPackageLoader.standardise(dir) }
        } ?? packages
        return candidates.flatMap { Self.productTargets(product, in: $0, paths: paths) ?? [] }
    }

    // MARK: - Helpers

    static func kind(_ type: String) -> TargetKind {
        switch type {
        case "test": .packageTests
        case "regular": .library
        default: .other
        }
    }

    /// `soleOfKind`: the package has one target of this type. SwiftPM then also accepts
    /// its sources directly under `Sources/` (or `Tests/`), with no `<TargetName>` folder.
    static func targetDirectory(_ t: PackageManifest.Target, in packageDir: URL, soleOfKind: Bool = false) -> URL {
        if let path = t.path { return packageDir.appendingPathComponent(path) }
        let roots: [String] = switch t.type {
        case "test": ["Tests", "Sources", "Source", "src", "srcs"]
        case "plugin": ["Plugins"]
        default: ["Sources", "Source", "src", "srcs"]
        }
        let fm = FileManager.default
        for root in roots {
            let candidate = packageDir.appendingPathComponent(root).appendingPathComponent(t.name)
            if fm.fileExists(atPath: candidate.path) { return candidate }
        }
        if soleOfKind {
            for root in roots {
                let candidate = packageDir.appendingPathComponent(root)
                if fm.fileExists(atPath: candidate.path) { return candidate }
            }
        }
        return packageDir.appendingPathComponent(roots[0]).appendingPathComponent(t.name)
    }

    static func versionedManifests(in dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names.filter { $0.hasPrefix("Package@swift-") && $0.hasSuffix(".swift") }
    }

    static func join(_ container: String, _ file: String) -> String {
        container.isEmpty ? file : container + "/" + file
    }

    static func productTargets(_ product: String, in package: LoadedPackage, paths: RepoPaths) -> [TargetID]? {
        guard let p = package.manifest.products.first(where: { $0.name == product }) else { return nil }
        let container = paths.relative(package.directory.path)
        return p.targets.map { TargetID(container: container, name: $0) }
    }

    private static func resolve(
        _ dep: PackageManifest.TargetDependency,
        from package: LoadedPackage,
        in all: [LoadedPackage],
        paths: RepoPaths,
        into target: inout Target
    ) {
        let container = paths.relative(package.directory.path)
        let localDeps: [LoadedPackage] = package.manifest.dependencies.compactMap {
            guard case let .local(_, _, path) = $0 else { return nil }
            let dir = SwiftPackageLoader.standardise(URL(fileURLWithPath: path, relativeTo: package.directory))
            return all.first { $0.directory == dir }
        }

        func matchesPackage(_ name: String, _ p: LoadedPackage) -> Bool {
            let lower = name.lowercased()
            return p.identity == lower || p.manifest.name.lowercased() == lower
        }

        switch dep {
        case let .target(name):
            target.dependencies.insert(TargetID(container: container, name: name))

        case let .byName(name):
            if package.manifest.targets.contains(where: { $0.name == name }) {
                target.dependencies.insert(TargetID(container: container, name: name))
                return
            }
            for p in localDeps {
                if let ids = productTargets(name, in: p, paths: paths) {
                    target.dependencies.formUnion(ids)
                    return
                }
            }
            target.external.insert(ExternalDependency(package: remoteIdentity(named: name, in: package) ?? name.lowercased(), product: name))

        case let .product(name, packageName):
            let scoped = packageName.map { pn in localDeps.filter { matchesPackage(pn, $0) } } ?? localDeps
            for p in scoped {
                if let ids = productTargets(name, in: p, paths: paths) {
                    target.dependencies.formUnion(ids)
                    return
                }
            }
            let identity = packageName.flatMap { remoteIdentity(named: $0, in: package) } ?? packageName?.lowercased() ?? name.lowercased()
            target.external.insert(ExternalDependency(package: identity, product: name))
        }
    }

    private static func remoteIdentity(named name: String, in package: LoadedPackage) -> String? {
        let lower = name.lowercased()
        for case let .remote(identity, depName) in package.manifest.dependencies
        where identity == lower || depName?.lowercased() == lower {
            return identity
        }
        return nil
    }
}
