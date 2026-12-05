import Foundation

/// The panel's OWN signing clock (v1.2). The app reads the expiry of
/// the provisioning profile it was installed with — the profile the
/// engine (or the guest) issued for THIS copy — straight out of its
/// bundle. No network, no agent: if parsing fails for any reason the
/// value is nil and the UI hides the row entirely.
enum CertInfo {

    /// ExpirationDate of the embedded provisioning profile.
    static var expirationDate: Date? {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        // The profile is a CMS blob with an XML plist inside; slice
        // out the plist document and parse just that.
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8)) else {
            return nil
        }
        let plistData = data[start.lowerBound..<end.upperBound]
        guard let plist = try? PropertyListSerialization.propertyList(from: plistData, options: [], format: nil),
              let dict = plist as? [String: Any],
              let date = dict["ExpirationDate"] as? Date else {
            return nil
        }
        return date
    }

    /// Whole days left until the profile expires (negative once it
    /// has). Nil when the profile can't be read.
    static var daysRemaining: Int? {
        guard let expiry = expirationDate else { return nil }
        return Int(ceil(expiry.timeIntervalSinceNow / 86400))
    }
}
