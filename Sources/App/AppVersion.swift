import Foundation

/// Single source of truth for the user-facing version. Keep in sync with
/// MARKETING_VERSION / CURRENT_PROJECT_VERSION in project.yml.
enum AppVersion {
    static var marketing: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev" }
    static var build: String { Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "0" }
    static var display: String { "\(marketing) (\(build))" }
}
