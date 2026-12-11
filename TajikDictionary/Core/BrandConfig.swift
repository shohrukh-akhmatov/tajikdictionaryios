import Foundation

/// Single source of truth for the user-visible brand and deep-link schemes.
/// To rename the app, change `appDisplayName` (and the store listing) only.
enum BrandConfig {
    static let appDisplayName = "Zabonomuz"
    static let deepLinkScheme = "zabonomuz"
    static let legacyScheme = "tajikdictionary"
    static let appShareURL = "https://zabonomuz.app"
}
