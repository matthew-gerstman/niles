import Foundation

/// External links surfaced in the app (submission prep, Nov 2026).
///
/// One place for every App Store metadata URL: Guideline 5.1.1(i) requires an
/// in-app privacy policy link even with no data collected, and 1.5 wants a
/// reachable support contact. The policy page itself is being written by a
/// separate task — when it lands, only this constant changes.
enum AppLinks {
    /// Hosted privacy policy (GitHub Pages site for Niles).
    static let privacyPolicyURL = URL(string: "https://matthew-gerstman.github.io/niles/privacy.html")!

    /// Support contact. A mailto so the row works before any support site
    /// exists.
    static let supportEmail = "mattgerstman@gmail.com"
    static var supportEmailURL: URL { URL(string: "mailto:\(supportEmail)")! }
}
