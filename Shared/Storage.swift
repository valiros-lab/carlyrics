import Foundation

/// Findet die App Group, mit der diese Kopie der App wirklich signiert wurde.
/// Sideloading-Tools benennen die Gruppe manchmal um, deshalb wird an mehreren Stellen gesucht.
enum AppGroup {
    static let defaultID = "group.de.valentin.carlyrics"

    static let identifier: String? = {
        var candidates: [String] = []

        // AltStore/SideStore schreiben umbenannte Gruppen in die Info.plist.
        if let alt = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] {
            candidates.append(contentsOf: alt)
        }

        // Gruppen aus dem eingebetteten Provisioning-Profil (Widget und Haupt-App).
        candidates.append(contentsOf: AppGroup.groupsFromProfile(in: Bundle.main.bundleURL))
        let hostAppURL = Bundle.main.bundleURL
            .deletingLastPathComponent()   // PlugIns
            .deletingLastPathComponent()   // CarLyrics.app
        if hostAppURL.pathExtension == "app" {
            candidates.append(contentsOf: AppGroup.groupsFromProfile(in: hostAppURL))
        }

        candidates.append(AppGroup.defaultID)

        for id in candidates {
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) != nil {
                return id
            }
        }
        return nil
    }()

    private static func groupsFromProfile(in bundleURL: URL) -> [String] {
        let url = bundleURL.appendingPathComponent("embedded.mobileprovision")
        guard let data = try? Data(contentsOf: url) else { return [] }
        let text = String(decoding: data, as: UTF8.self)
        guard let start = text.range(of: "<?xml"),
              let end = text.range(of: "</plist>"),
              start.lowerBound < end.upperBound else { return [] }
        let xml = String(text[start.lowerBound..<end.upperBound])
        guard let xmlData = xml.data(using: .utf8),
              let plist = try? PropertyListSerialization.propertyList(from: xmlData, options: [], format: nil) as? [String: Any],
              let entitlements = plist["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String] else {
            return []
        }
        return groups
    }
}

/// Gemeinsamer Speicher für App und Widget.
/// Wenn die App Group funktioniert, teilen sich beide denselben Speicher.
/// Sonst hat jede Seite ihren eigenen (dann braucht das Widget den „Widget-Code“).
final class Store {
    static let shared = Store()

    let defaults: UserDefaults
    let isShared: Bool
    let containerURL: URL

    private init() {
        if let id = AppGroup.identifier,
           let groupDefaults = UserDefaults(suiteName: id),
           let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: id) {
            defaults = groupDefaults
            isShared = true
            containerURL = url
        } else {
            defaults = .standard
            isShared = false
            containerURL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
        }
    }

    private enum Key {
        static let clientID = "clientID"
        static let refreshToken = "refreshToken"
        static let accessToken = "accessToken"
        static let accessTokenExpiry = "accessTokenExpiry"
        static let authorizedAt = "authorizedAt"
        static let leadTime = "leadTime"
        static let lastImportedCode = "lastImportedCode"
    }

    var clientID: String? {
        get { defaults.string(forKey: Key.clientID) }
        set { defaults.set(newValue, forKey: Key.clientID) }
    }

    var refreshToken: String? {
        get { defaults.string(forKey: Key.refreshToken) }
        set { defaults.set(newValue, forKey: Key.refreshToken) }
    }

    var accessToken: String? {
        get { defaults.string(forKey: Key.accessToken) }
        set { defaults.set(newValue, forKey: Key.accessToken) }
    }

    var accessTokenExpiry: Date? {
        get { defaults.object(forKey: Key.accessTokenExpiry) as? Date }
        set { defaults.set(newValue, forKey: Key.accessTokenExpiry) }
    }

    /// Zeitpunkt des Spotify-Logins (Spotify lässt den Login nach 6 Monaten ablaufen).
    var authorizedAt: Date? {
        get { defaults.object(forKey: Key.authorizedAt) as? Date }
        set { defaults.set(newValue, forKey: Key.authorizedAt) }
    }

    /// Wie viele Sekunden eine Zeile früher erscheint, damit man sie rechtzeitig lesen kann.
    var leadTime: Double {
        get { defaults.object(forKey: Key.leadTime) as? Double ?? 0.4 }
        set { defaults.set(newValue, forKey: Key.leadTime) }
    }

    var lastImportedCode: String? {
        get { defaults.string(forKey: Key.lastImportedCode) }
        set { defaults.set(newValue, forKey: Key.lastImportedCode) }
    }

    var isLoggedIn: Bool {
        (refreshToken?.isEmpty == false) && (clientID?.isEmpty == false)
    }

    func saveLogin(clientID: String, token: TokenResponse) {
        self.clientID = clientID
        accessToken = token.accessToken
        accessTokenExpiry = Date().addingTimeInterval(TimeInterval(token.expiresIn))
        if let refresh = token.refreshToken {
            refreshToken = refresh
        }
        authorizedAt = Date()
    }

    func logout() {
        refreshToken = nil
        accessToken = nil
        accessTokenExpiry = nil
        authorizedAt = nil
    }
}

/// Fallback, falls die App Group nach dem Sideloading nicht funktioniert:
/// Die App erzeugt einen Code (Client ID + eigener Refresh-Token), den man einmal im Widget einfügt.
enum WidgetCode {
    static func make(clientID: String, refreshToken: String) -> String {
        let raw = "\(clientID)|\(refreshToken)"
        return Data(raw.utf8).base64EncodedString()
    }

    static func parse(_ code: String) -> (clientID: String, refreshToken: String)? {
        let cleaned = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = Data(base64Encoded: cleaned),
              let raw = String(data: data, encoding: .utf8) else { return nil }
        let parts = raw.split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
        return (parts[0], parts[1])
    }

    /// Übernimmt einen neu eingefügten Code in den Speicher des Widgets.
    static func importIfNew(_ code: String?, into store: Store) {
        guard let code = code?.trimmingCharacters(in: .whitespacesAndNewlines), !code.isEmpty,
              code != store.lastImportedCode,
              let parsed = parse(code) else { return }
        store.clientID = parsed.clientID
        store.refreshToken = parsed.refreshToken
        store.accessToken = nil
        store.accessTokenExpiry = nil
        store.authorizedAt = Date()
        store.lastImportedCode = code
    }
}
