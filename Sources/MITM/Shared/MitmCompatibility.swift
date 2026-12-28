import Foundation

enum MitmCompatibility {
    static var isVulnerable: Bool {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return isVulnerable(
            major: version.majorVersion,
            minor: version.minorVersion,
            patch: version.patchVersion
        )
    }

    static func isVulnerable(major: Int, minor: Int, patch: Int) -> Bool {
        switch major {
        case 27:
            return minor < 3 || (minor == 3 && patch < 1)
        case 26:
            return true
        case 18:
            return minor < 7 || (minor == 7 && patch < 13)
        case 17:
            return minor < 7 || (minor == 7 && patch < 12)
        case ..<17:
            return true
        default:
            return false
        }
    }

    static var unsupportedMessage: String {
        L("当前系统版本已修复 MITM 所需漏洞，WLOC 代理不可用。需要 iOS 26.x，或 iOS 27.3.1 / 18.7.13 / 17.7.12 之前的版本。")
    }
}
