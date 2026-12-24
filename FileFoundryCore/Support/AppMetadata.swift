import Foundation

public enum AppMetadata {
    public static let name = "File Foundry"
    public static let bundleIdentifier = "com.junowoz.filefoundry"
    /// Read from the app itself. A second copy written here once stayed behind on a release, so the updated app
    /// kept offering the version it already was.
    public static let version = version(info: Bundle.main.infoDictionary)

    /// "0.0.0" outside File Foundry.app (tests, `swift run`), where the main bundle is some other program.
    static func version(info: [String: Any]?) -> String {
        guard info?["CFBundleIdentifier"] as? String == bundleIdentifier,
              let version = info?["CFBundleShortVersionString"] as? String else { return "0.0.0" }
        return version
    }
    public static let releasesURL = URL(string: "https://github.com/junowoz/file-foundry/releases")!
    public static let latestReleaseAPIURL = URL(string: "https://api.github.com/repos/junowoz/file-foundry/releases/latest")!
    public static let repositoryURL = URL(string: "https://github.com/junowoz/file-foundry")!
}
