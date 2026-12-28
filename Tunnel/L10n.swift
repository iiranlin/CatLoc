import Foundation

/// Looks up a UI string in Localizable.xcstrings. The Chinese source text is
/// the key, so untranslated contexts keep showing the original wording.
func L(_ key: String) -> String {
    NSLocalizedString(key, comment: "")
}
