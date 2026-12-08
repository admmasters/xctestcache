import Foundation
import PathKit
import XcodeProj

/// Builds the full target graph for an entry point: Xcode projects plus every
/// local Swift package reachable from them.
public struct GraphBuilder {
    public let paths: RepoPaths
    public let projectInputs: [String]

    public init(paths: RepoPaths, projectInputs: [String] = []) {
        self.paths = paths
        self.projectInputs = projectInputs
    }

    public func build(_ entry: Entry) throws -> TargetGraph {
        var projectURLs: [URL] = []
        var packageRoots: [URL] = []
        var sharedInputs = projectInputs

        switch entry {
        case let .workspace(url):
            let ws = try XCWorkspace(path: Path(url.path))
            let base = url.deletingLastPathComponent()
            collect(ws.data.children, base: base, workspaceDir: base, projects: &projectURLs, packages: &packageRoots)
            sharedInputs.append(paths.relative(url.appendingPathComponent("contents.xcworkspacedata").path))
            sharedInputs.append(paths.relative(url.appendingPathComponent("xcshareddata/swiftpm/Package.resolved").path))
        case let .project(url):
            projectURLs = [url]
        case let .package(url):
            packageRoots = [url]
        }

        let loader = XcodeProjectLoader(paths: paths)
        let opened = try projectURLs.map { try loader.open($0) }
        for project in opened { packageRoots += loader.packageRoots(of: project) }

        let packages = try SwiftPackageLoader.load(roots: packageRoots)
        let packageTargets = PackageTargets(packages: packages, paths: paths)

        var graph = TargetGraph(targets: packageTargets.targets)
        for project in opened {
            for target in loader.targets(of: project, packages: packageTargets, projectInputs: sharedInputs) {
                graph.insert(target)
            }
        }
        return graph
    }

    private func collect(_ elements: [XCWorkspaceDataElement], base: URL, workspaceDir: URL, projects: inout [URL], packages: inout [URL]) {
        for element in elements {
            switch element {
            case let .file(ref):
                let url = Self.resolve(ref.location, base: base, workspaceDir: workspaceDir)
                if url.pathExtension == "xcodeproj" {
                    projects.append(url)
                } else if FileManager.default.fileExists(atPath: url.appendingPathComponent("Package.swift").path) {
                    packages.append(url)
                }
            case let .group(group), let .fileSystemSynchronizedGroup(group):
                collect(group.children, base: Self.resolve(group.location, base: base, workspaceDir: workspaceDir), workspaceDir: workspaceDir, projects: &projects, packages: &packages)
            }
        }
    }

    /// `group:` paths are relative to the enclosing group, `container:` paths to the workspace's directory.
    static func resolve(_ location: XCWorkspaceDataElementLocationType, base: URL, workspaceDir: URL) -> URL {
        switch location {
        case let .absolute(path): URL(fileURLWithPath: path)
        case let .container(path): workspaceDir.appendingPathComponent(path)
        default: base.appendingPathComponent(location.path)
        }
    }
}
