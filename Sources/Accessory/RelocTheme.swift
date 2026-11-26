import SwiftUI
import UIKit

enum RelocTheme {
    static let accent = Color(red: 0.23, green: 0.41, blue: 0.88)
    static let accentDeep = Color(red: 0.19, green: 0.28, blue: 0.69)
    static let emerald = LocusTheme.statusGood
    static let crimson = LocusTheme.danger

    static func hapticLight() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }
}

/// Settings-style rounded colored icon badge.
struct SettingsIconBadge: View {
    let systemName: String
    let color: Color

    var body: some View {
        Image(systemName: systemName)
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 28, height: 28)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
