import Foundation
import PathKit
import XcodeProj

/// Reads `.xcodeproj` files into graph targets.
///
/// Loading happens in two steps because Xcode targets can depend on local
/// package products: first `open` every project to discover package roots,
/// then `targets(...)` once the packages are loaded.
public struct XcodeProjectLoader {
    public struct OpenProject {
        let url: URL
        let project: XcodeProj
        var sourceRoot: URL { url.deletingLastPathComponent() }
    }

    public let paths: RepoPaths

    public init(paths: RepoPaths) {
        self.paths = paths
    }

    public func open(_ url: URL) throws -> OpenProject {
        OpenProject(url: url.standardizedFileURL, project: try XcodeProj(path: Path(url.path)))
    }

    /// Local Swift packages the project references.
    public func packageRoots(of open: OpenProject) -> [URL] {
        var roots: [URL] = []
        for ref in open.project.pbxproj.rootObject?.localPackages ?? [] {
            roots.append(open.sourceRoot.appendingPathComponent(ref.relativePath))
        }
        // Older projects add a package as a plain folder reference.
        let fm = FileManager.default
        for ref in open.project.pbxproj.fileReferences {
            guard let full = try? ref.fullPath(sourceRoot: open.sourceRoot.path) else { continue }
            if fm.fileExists(atPath: full + "/Package.swift") {
                roots.append(URL(fileURLWithPath: full))
            }
        }
        // Xcode also treats every package inside a synchronized folder as a local
        // package, with no package reference in the pbxproj.
        for group in open.project.pbxproj.fileSystemSynchronizedRootGroups {
            guard let full = try? group.fullPath(sourceRoot: open.sourceRoot.path) else { continue }
            roots += Self.packages(under: URL(fileURLWithPath: full))
        }
        return roots
    }

    /// Package directories under `dir`. Like Xcode, stops descending at a package.
    static func packages(under dir: URL) -> [URL] {
        let fm = FileManager.default
        if fm.fileExists(atPath: dir.appendingPathComponent("Package.swift").path) { return [dir] }
        let skipped: Set<String> = [".build", "DerivedData", "node_modules", "Pods", "xcuserdata"]
        guard let children = try? fm.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.skipsHiddenFiles]
        ) else { return [] }
        var found: [URL] = []
        for child in children where !skipped.contains(child.lastPathComponent) {
            let values = try? child.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isDirectory == true, values?.isSymbolicLink != true else { continue }
            guard child.pathExtension != "xcodeproj", child.pathExtension != "xcworkspace" else { continue }
            found += packages(under: child)
        }
        return found
    }

    /// Targets for one project.
    ///
    /// - Parameter projectInputs: extra repo-relative files that define the project
    ///   (e.g. XcodeGen's `project.yml`); every target in the project owns them.
    public func targets(of open: OpenProject, packages: PackageTargets, projectInputs: [String]) -> [Target] {
        let container = paths.relative(open.url.path)
        let sourceRoot = open.sourceRoot.path
        let pbxproj = open.project.pbxproj
        let hasRemotePackages = !(pbxproj.rootObject?.remotePackages ?? []).isEmpty

        // Everything in the .xcodeproj bundle (pbxproj, schemes, Package.resolved)
        // plus project-level xcconfigs affects every target.
        var shared: Set<OwnedPath> = [.directory(container)]
        for input in projectInputs { shared.insert(.file(input)) }
        for config in pbxproj.rootObject?.buildConfigurationList?.buildConfigurations ?? [] {
            if let xcconfig = try? config.baseConfiguration?.fullPath(sourceRoot: sourceRoot) {
                shared.insert(.file(paths.relative(xcconfig)))
            }
        }

        let nativeTargets = pbxproj.nativeTargets
        var result: [Target] = []
        for native in nativeTargets {
            let productFile = native.product?.path ?? "\(native.productName ?? native.name).\(native.productType?.fileExtension ?? "")"
            var target = Target(
                id: TargetID(container: container, name: native.name),
                kind: Self.kind(native.productType),
                buildable: Buildable(
                    blueprintID: native.uuid,
                    buildableName: productFile,
                    containerName: open.url.deletingPathExtension().lastPathComponent
                )
            )
            target.owned = shared

            for phase in native.buildPhases {
                for buildFile in phase.files ?? [] {
                    guard let element = buildFile.file else { continue }
                    for path in Self.paths(of: element, sourceRoot: sourceRoot) {
                        own(path, in: &target)
                    }
                }
            }
            for group in native.fileSystemSynchronizedGroups ?? [] {
                if let full = try? group.fullPath(sourceRoot: sourceRoot) {
                    target.owned.insert(.directory(paths.relative(full)))
                }
            }

            for config in native.buildConfigurationList?.buildConfigurations ?? [] {
                if let xcconfig = try? config.baseConfiguration?.fullPath(sourceRoot: sourceRoot) {
                    target.owned.insert(.file(paths.relative(xcconfig)))
                }
                for key in ["INFOPLIST_FILE", "CODE_SIGN_ENTITLEMENTS"] {
                    if let value = config.buildSettings[key]?.stringValue,
                       let path = Self.expandSourceRoot(value, sourceRoot: sourceRoot) {
                        own(path, in: &target)
                    }
                }
                // Hosted unit tests and UI tests depend on their host app.
                if let name = config.buildSettings["TEST_TARGET_NAME"]?.stringValue,
                   let host = nativeTargets.first(where: { $0.name == name }) {
                    target.dependencies.insert(TargetID(container: container, name: host.name))
                }
                if let testHost = config.buildSettings["TEST_HOST"]?.stringValue,
                   let appName = Self.appName(fromTestHost: testHost),
                   let host = nativeTargets.first(where: { ($0.productName ?? $0.name) == appName || $0.name == appName }) {
                    target.dependencies.insert(TargetID(container: container, name: host.name))
                }
            }

            for dep in native.dependencies {
                if let t = dep.target {
                    target.dependencies.insert(TargetID(container: container, name: t.name))
                } else if let proxy = dep.targetProxy, let name = proxy.remoteInfo {
                    switch proxy.containerPortal {
                    case let .fileReference(ref):
                        if let other = try? ref.fullPath(sourceRoot: sourceRoot) {
                            target.dependencies.insert(TargetID(container: paths.relative(other), name: name))
                        }
                    case .project:
                        target.dependencies.insert(TargetID(container: container, name: name))
                    case .unknownObject:
                        break
                    }
                }
            }

            // Build-tool plugins are attached as target dependencies on a product, not listed in
            // packageProductDependencies.
            let pluginProducts = native.dependencies.compactMap(\.product)
            for product in (native.packageProductDependencies ?? []) + pluginProducts {
                if let remote = product.package {
                    let identity = Self.identity(fromURL: remote.repositoryURL ?? remote.name ?? product.productName)
                    target.external.insert(ExternalDependency(package: identity, product: product.productName))
                    continue
                }
                let ids = packages.targets(forProduct: product.productName)
                if ids.isEmpty {
                    let pkg = hasRemotePackages ? "unknown" : "missing"
                    target.external.insert(ExternalDependency(package: pkg, product: product.productName))
                } else {
                    target.dependencies.formUnion(ids)
                }
            }

            result.append(target)
        }
        return result
    }

    // MARK: - Helpers

    private func own(_ absolute: String, in target: inout Target) {
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: absolute, isDirectory: &isDir)
        let rel = paths.relative(absolute)
        if exists, isDir.boolValue {
            target.owned.insert(.directory(rel))
        } else {
            target.owned.insert(.file(rel))
            target.sourceDirectories.insert((rel as NSString).deletingLastPathComponent)
        }
    }

    static func paths(of element: PBXFileElement, sourceRoot: String) -> [String] {
        if let variant = element as? PBXVariantGroup {
            return variant.children.flatMap { paths(of: $0, sourceRoot: sourceRoot) }
        }
        guard let full = try? element.fullPath(sourceRoot: sourceRoot) else { return [] }
        return [full]
    }

    static func expandSourceRoot(_ value: String, sourceRoot: String) -> String? {
        var v = value
        for prefix in ["$(SRCROOT)/", "${SRCROOT}/", "$(PROJECT_DIR)/", "${PROJECT_DIR}/"] where v.hasPrefix(prefix) {
            v.removeFirst(prefix.count)
        }
        if v.contains("$(") || v.contains("${") { return nil }
        return v.hasPrefix("/") ? v : sourceRoot + "/" + v
    }

    static func appName(fromTestHost value: String) -> String? {
        guard let range = value.range(of: #"[^/]+(?=\.app/)"#, options: .regularExpression) else { return nil }
        return String(value[range])
    }

    static func identity(fromURL url: String) -> String {
        var last = url.split(separator: "/").last.map(String.init) ?? url
        if last.hasSuffix(".git") { last.removeLast(4) }
        return last.lowercased()
    }

    static func kind(_ type: PBXProductType?) -> TargetKind {
        switch type {
        case .application?, .watchApp?, .watch2App?, .watch2AppContainer?, .messagesApplication?, .onDemandInstallCapableApplication?:
            .application
        case .appExtension?, .extensionKitExtension?, .tvExtension?, .watchExtension?, .watch2Extension?,
             .messagesExtension?, .stickerPack?, .intentsServiceExtension?:
            .appExtension
        case .framework?, .staticFramework?:
            .framework
        case .dynamicLibrary?, .staticLibrary?:
            .library
        case .unitTestBundle?, .ocUnitTestBundle?:
            .unitTests
        case .uiTestBundle?:
            .uiTests
        default:
            .other
        }
    }
}
