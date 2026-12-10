import Foundation

/// Where xcodebuild puts build output for the generated workspace.
public enum DerivedData {
    /// Xcode's DerivedData root: the location set in Xcode's settings, else the default.
    public static var defaultRoot: URL {
        if let custom = UserDefaults(suiteName: "com.apple.dt.Xcode")?.string(forKey: "IDECustomDerivedDataLocation"),
           custom.hasPrefix("/") {
            return URL(fileURLWithPath: custom)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Developer/Xcode/DerivedData")
    }

    /// The DerivedData folder for `workspace`: `-derivedDataPath` if the arguments pass one
    /// (relative paths are relative to `repoRoot`, where xcodebuild runs), else the folder under
    /// `root` whose `info.plist` names the workspace. Nil before the first build.
    public static func locate(workspace: URL, xcodebuildArguments: [String], repoRoot: URL, root: URL = defaultRoot) -> URL? {
        if let index = xcodebuildArguments.firstIndex(of: "-derivedDataPath"),
           xcodebuildArguments.indices.contains(index + 1) {
            let path = xcodebuildArguments[index + 1]
            return path.hasPrefix("/") ? URL(fileURLWithPath: path) : repoRoot.appendingPathComponent(path)
        }
        let wanted = workspace.standardizedFileURL.path
        let folders = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return folders.first { folder in
            guard let data = try? Data(contentsOf: folder.appendingPathComponent("info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let path = plist["WorkspacePath"] as? String
            else { return false }
            return URL(fileURLWithPath: path).standardizedFileURL.path == wanted
        }
    }
}

/// Xcode copies each package's resource bundle (`<Package>_<Target>.bundle`) into every test
/// bundle and app that links the target. An incremental build sometimes updates the bundle in
/// the products folder but not those copies, so a test sees an old set of resources: a newly
/// added `.strings` table is missing and lookups return the raw key. Deleting the copies before
/// a build makes Xcode copy them again; they are small, and only targets about to run lose them.
public enum StaleResources {
    /// The embedded resource bundles to delete before building and running `targetName`.
    /// `configDirectory` is one `Build/Products/<Configuration>-<platform>` folder.
    static func embeddedBundles(for targetName: String, in configDirectory: URL) -> [URL] {
        let testBundle = "\(targetName).xctest"
        var found = children(of: configDirectory.appendingPathComponent(testBundle), withExtension: "bundle")
        // An app-hosted test bundle lives in its host app, which runs the tests and holds its
        // own copies, so those are refreshed too. Only the app that hosts this target.
        for app in children(of: configDirectory, withExtension: "app") {
            let hosted = app.appendingPathComponent("PlugIns/\(testBundle)")
            guard FileManager.default.fileExists(atPath: hosted.path) else { continue }
            found += children(of: hosted, withExtension: "bundle")
            found += children(of: app, withExtension: "bundle")
        }
        return found
    }

    /// Every embedded resource bundle to delete before building `targetNames`, across each
    /// configuration and platform folder under `derivedData`.
    public static func bundles(for targetNames: [String], derivedData: URL) -> [URL] {
        let products = derivedData.appendingPathComponent("Build/Products")
        let configs = (try? FileManager.default.contentsOfDirectory(at: products, includingPropertiesForKeys: nil)) ?? []
        var found = Set<URL>()
        for config in configs {
            for name in targetNames {
                found.formUnion(embeddedBundles(for: name, in: config))
            }
        }
        return found.sorted { $0.path < $1.path }
    }

    /// Children of `directory` with the given path extension.
    static func children(of directory: URL, withExtension pathExtension: String) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.filter { $0.pathExtension == pathExtension }
    }
}
