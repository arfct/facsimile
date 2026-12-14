import Foundation

/// Setup's VERSION row: the version people see, the build number and the
/// commit the build was made from, as "0.1 (22) · 0AEFDFC". The number and
/// the commit come from git at build time (ios/scripts/stamp-build.sh), the
/// same line as Android's SetupSheet shows.
enum BuildInfo {
    static func line(_ info: [String: Any]?) -> String {
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        let commit = (info?["FacsimileCommit"] as? String ?? "").prefix(7).uppercased()
        return commit.isEmpty ? "\(version) (\(build))" : "\(version) (\(build)) · \(commit)"
    }

    static var current: String { line(Bundle.main.infoDictionary) }
}
