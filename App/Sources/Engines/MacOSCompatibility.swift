import Foundation

/// Policy is injectable; each use of a newer API also has a real availability guard.
struct MacOSCompatibility: Sendable {
    let usesExpandedStatusInterface: Bool
    let usesModernAudio: Bool
    let usesTranslationStrategy: Bool
    init(systemVersion: OperatingSystemVersion,forceMacOS26Paths: Bool = false) {
        usesExpandedStatusInterface = !forceMacOS26Paths && systemVersion.majorVersion >= 27
        usesModernAudio = !forceMacOS26Paths && systemVersion.majorVersion >= 27
        usesTranslationStrategy = !forceMacOS26Paths && (systemVersion.majorVersion > 26 || (systemVersion.majorVersion == 26 && systemVersion.minorVersion >= 4))
    }
    static func configured(systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,arguments: [String] = ProcessInfo.processInfo.arguments) -> Self {
        #if DEBUG
        return Self(systemVersion: systemVersion,forceMacOS26Paths: arguments.contains("-ForceMacOS26Paths"))
        #else
        return Self(systemVersion: systemVersion)
        #endif
    }
    static let current = configured()
}
