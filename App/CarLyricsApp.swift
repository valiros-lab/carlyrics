import SwiftUI
import UIKit
import WidgetKit
import AuthenticationServices

@main
struct CarLyricsApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .preferredColorScheme(.dark)
        }
    }
}

// MARK: - Spotify-Login im Browserfenster

@MainActor
final class WebLogin: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func start(url: URL, callbackScheme: String) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: url, callbackURLScheme: callbackScheme) { callbackURL, error in
                if let callbackURL = callbackURL {
                    continuation.resume(returning: callbackURL)
                } else if let authError = error as? ASWebAuthenticationSessionError,
                          authError.code == .canceledLogin {
                    continuation.resume(throwing: CarLyricsError.cancelled)
                } else {
                    continuation.resume(throwing: error ?? (CarLyricsError.cancelled as Error))
                }
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.session = session
            if !session.start() {
                continuation.resume(throwing: CarLyricsError.message("Login konnte nicht gestartet werden."))
            }
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let window = scenes.flatMap({ $0.windows }).first(where: { $0.isKeyWindow }) {
            return window
        }
        if let scene = scenes.first {
            return UIWindow(windowScene: scene)
        }
        return ASPresentationAnchor()
    }
}

// MARK: - Logik der App

@MainActor
final class AppModel: ObservableObject {
    @Published var clientIDInput: String
    @Published var isLoggedIn: Bool
    @Published var snapshot: PlaybackSnapshot? = nil
    @Published var lyrics: SongLyrics? = nil
    @Published var lyricsLoading = false
    @Published var statusText: String? = nil
    @Published var widgetCodeCopied = false
    @Published var busy = false
    @Published var leadTime: Double {
        didSet { Store.shared.leadTime = leadTime }
    }

    let isShared: Bool
    private let store: Store
    private let webLogin: WebLogin
    private var pollTask: Task<Void, Never>?
    private var lyricsTrackKey: String?

    init() {
        let shared = Store.shared
        store = shared
        webLogin = WebLogin()
        clientIDInput = shared.clientID ?? ""
        isLoggedIn = shared.isLoggedIn
        leadTime = shared.leadTime
        isShared = shared.isShared
    }

    var loginExpiry: Date? {
        store.authorizedAt?.addingTimeInterval(180 * 24 * 3600)
    }

    // Spotify verbinden
    func connect() {
        let clientID = clientIDInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clientID.isEmpty else {
            statusText = "Bitte zuerst die Client ID einfügen."
            return
        }
        Task {
            busy = true
            defer { busy = false }
            do {
                let token = try await runLogin(clientID: clientID)
                store.saveLogin(clientID: clientID, token: token)
                isLoggedIn = true
                statusText = nil
                WidgetCenter.shared.reloadAllTimelines()
                await refresh()
            } catch CarLyricsError.cancelled {
                statusText = nil
            } catch {
                statusText = error.localizedDescription
            }
        }
    }

    // Eigener Zugang nur für das Widget (Fallback ohne App Group)
    func copyWidgetCode() {
        guard let clientID = store.clientID, !clientID.isEmpty else { return }
        Task {
            busy = true
            defer { busy = false }
            do {
                let token = try await runLogin(clientID: clientID)
                guard let refresh = token.refreshToken else {
                    statusText = "Spotify hat keinen Refresh-Token geliefert."
                    return
                }
                UIPasteboard.general.string = WidgetCode.make(clientID: clientID, refreshToken: refresh)
                widgetCodeCopied = true
            } catch CarLyricsError.cancelled {
                statusText = nil
            } catch {
                statusText = error.localizedDescription
            }
        }
    }

    func logout() {
        store.logout()
        isLoggedIn = false
        snapshot = nil
        lyrics = nil
        lyricsTrackKey = nil
        WidgetCenter.shared.reloadAllTimelines()
    }

    private func runLogin(clientID: String) async throws -> TokenResponse {
        let verifier = SpotifyAuth.makeVerifier()
        let state = SpotifyAuth.makeState()
        guard let url = SpotifyAuth.authorizeURL(clientID: clientID,
                                                 challenge: SpotifyAuth.challenge(for: verifier),
                                                 state: state) else {
            throw CarLyricsError.message("Login-Adresse ungültig.")
        }
        let callback = try await webLogin.start(url: url, callbackScheme: SpotifyAuth.callbackScheme)
        let items = URLComponents(url: callback, resolvingAgainstBaseURL: false)?.queryItems ?? []
        if let spotifyError = items.first(where: { $0.name == "error" })?.value {
            throw CarLyricsError.message("Spotify hat abgelehnt: \(spotifyError)")
        }
        guard items.first(where: { $0.name == "state" })?.value == state,
              let code = items.first(where: { $0.name == "code" })?.value else {
            throw CarLyricsError.message("Antwort von Spotify war unvollständig.")
        }
        return try await SpotifyAuth.exchange(code: code, verifier: verifier, clientID: clientID)
    }

    // Wiedergabe abfragen
    func refresh() async {
        guard store.isLoggedIn else { return }
        do {
            let token = try await SpotifyAuth.validAccessToken(store: store)
            let fetched = try await SpotifyAPI.currentlyPlaying(token: token)
            snapshot = fetched
            guard let current = fetched else {
                lyricsTrackKey = nil
                lyrics = nil
                lyricsLoading = false
                return
            }
            if current.track.key != lyricsTrackKey {
                let key = current.track.key
                lyricsTrackKey = key
                lyrics = nil
                lyricsLoading = true
                let found = await LyricsService.lyrics(for: current.track)
                if lyricsTrackKey == key {
                    lyrics = found
                    lyricsLoading = false
                }
                // neuer Song -> Widget gleich mit synchronisieren
                WidgetCenter.shared.reloadAllTimelines()
            }
            if statusText != nil && isLoggedIn { statusText = nil }
        } catch CarLyricsError.loginExpired {
            isLoggedIn = false
            statusText = CarLyricsError.loginExpired.localizedDescription
        } catch CarLyricsError.notLoggedIn {
            isLoggedIn = false
        } catch {
            statusText = error.localizedDescription
        }
    }

    func startPolling() {
        pollTask?.cancel()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
            }
        }
    }

    func stopPolling() {
        pollTask?.cancel()
        pollTask = nil
    }

    func currentLineIndex(at date: Date) -> Int? {
        guard let snapshot = snapshot, let lines = lyrics?.lines, !lines.isEmpty else { return nil }
        let position = snapshot.position(at: date) + leadTime
        return lines.lastIndex { $0.time <= position }
    }
}

// MARK: - Oberfläche

struct ContentView: View {
    @ObservedObject var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        NavigationStack {
            Form {
                nowPlayingSection
                spotifySection
                widgetSection
                carPlaySection
                settingsSection
            }
            .navigationTitle("CarLyrics")
        }
        .onAppear { model.startPolling() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                model.startPolling()
            } else {
                model.stopPolling()
                if phase == .background {
                    WidgetCenter.shared.reloadAllTimelines()
                }
            }
        }
    }

    // Gerade läuft
    private var nowPlayingSection: some View {
        Section {
            if !model.isLoggedIn {
                Text("Verbinde zuerst Spotify (siehe unten).")
                    .foregroundStyle(.secondary)
            } else if let snapshot = model.snapshot {
                VStack(alignment: .leading, spacing: 2) {
                    Text(snapshot.track.title).font(.headline)
                    Text(snapshot.track.allArtists).font(.subheadline).foregroundStyle(.secondary)
                    if !snapshot.isPlaying {
                        Text("⏸ Pausiert").font(.caption).foregroundStyle(.secondary)
                    }
                }
                TimelineView(.periodic(from: .now, by: 0.25)) { context in
                    lyricsView(at: context.date)
                }
            } else {
                Text("Gerade läuft nichts auf Spotify.")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Gerade läuft")
        }
    }

    @ViewBuilder
    private func lyricsView(at date: Date) -> some View {
        if model.lyricsLoading {
            ProgressView("Suche Lyrics …")
        } else if let lyrics = model.lyrics, lyrics.isSynced {
            let index = model.currentLineIndex(at: date)
            VStack(alignment: .leading, spacing: 10) {
                ForEach(-1...2, id: \.self) { offset in
                    let lineIndex = (index ?? -1) + offset
                    if lineIndex >= 0 && lineIndex < lyrics.lines.count {
                        Text(LyricsSchedule.display(lyrics.lines[lineIndex].text))
                            .font(offset == 0 ? Font.title2.bold() : Font.body)
                            .foregroundStyle(offset == 0 ? Color.white : Color.white.opacity(0.4))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(.vertical, 6)
        } else if model.lyrics?.instrumental == true {
            Text("🎸 Instrumental")
        } else {
            Text("Keine zeitgenauen Lyrics gefunden.")
                .foregroundStyle(.secondary)
        }
    }

    // Spotify
    private var spotifySection: some View {
        Section {
            if model.isLoggedIn {
                Label("Mit Spotify verbunden", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                if let expiry = model.loginExpiry {
                    Text("Spotify verlangt spätestens am \(expiry.formatted(date: .abbreviated, time: .omitted)) einen neuen Login.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Button("Abmelden", role: .destructive) { model.logout() }
            } else {
                TextField("Client ID aus dem Spotify-Dashboard", text: $model.clientIDInput)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(.system(.body, design: .monospaced))
                Button {
                    model.connect()
                } label: {
                    Label("Mit Spotify verbinden", systemImage: "link")
                }
                .disabled(model.busy)
                Text("Redirect URI im Spotify-Dashboard: carlyrics-login://callback")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            if let status = model.statusText {
                Text(status)
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
        } header: {
            Text("Spotify")
        }
    }

    // Widget
    private var widgetSection: some View {
        Section {
            if model.isShared {
                Label("Widget ist automatisch verbunden", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                DisclosureGroup("Widget zeigt trotzdem „Widget-Code fehlt“?") {
                    Text("Tippe hier, halte dann das Widget auf dem Home-Bildschirm gedrückt → „Widget bearbeiten“ → Code einfügen.")
                        .font(.footnote)
                    Button {
                        model.copyWidgetCode()
                    } label: {
                        Label("Widget-Code kopieren", systemImage: "doc.on.doc")
                    }
                    .disabled(!model.isLoggedIn || model.busy)
                    if model.widgetCodeCopied {
                        Text("Code kopiert ✅").font(.footnote).foregroundStyle(.green)
                    }
                }
                .font(.footnote)
            } else {
                Label("Widget braucht einen Code", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("Die automatische Verbindung zum Widget hat beim Installieren nicht geklappt. So geht's trotzdem: Tippe auf „Widget-Code kopieren“. Füge dann ein CarLyrics-Widget auf dem Home-Bildschirm hinzu, halte es gedrückt → „Widget bearbeiten“ → Code einfügen. Danach funktioniert es auch auf CarPlay.")
                    .font(.footnote)
                Button {
                    model.copyWidgetCode()
                } label: {
                    Label("Widget-Code kopieren", systemImage: "doc.on.doc")
                }
                .disabled(!model.isLoggedIn || model.busy)
                if model.widgetCodeCopied {
                    Text("Code kopiert ✅").font(.footnote).foregroundStyle(.green)
                }
            }
            Button {
                WidgetCenter.shared.reloadAllTimelines()
            } label: {
                Label("Widget jetzt synchronisieren", systemImage: "arrow.clockwise")
            }
        } header: {
            Text("Widget")
        }
    }

    // CarPlay
    private var carPlaySection: some View {
        Section {
            Text("1. iPhone auf iOS 26 oder neuer.")
            Text("2. Einstellungen → Allgemein → CarPlay → dein Auto → Widgets → „CarLyrics“ hinzufügen.")
            Text("3. Im Auto auf dem CarPlay-Startbildschirm nach rechts wischen.")
            Text("Hängt der Text nach einem Skip hinterher: auf ↻ im Widget tippen oder diese App kurz öffnen.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        } header: {
            Text("Auf CarPlay anzeigen")
        }
    }

    // Einstellungen
    private var settingsSection: some View {
        Section {
            Stepper(value: $model.leadTime, in: 0...2, step: 0.1) {
                Text("Zeile früher zeigen: \(model.leadTime, specifier: "%.1f") s")
            }
        } header: {
            Text("Einstellungen")
        } footer: {
            Text("Beim Fahren nur kurz hinschauen – Mitlesen ist eher was für Beifahrer.")
        }
    }
}
