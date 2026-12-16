import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

// MARK: - Fehler

enum CarLyricsError: LocalizedError {
    case notLoggedIn
    case loginExpired
    case cancelled
    case badResponse(Int, String)
    case message(String)

    var errorDescription: String? {
        switch self {
        case .notLoggedIn: return "Nicht mit Spotify verbunden."
        case .loginExpired: return "Spotify-Login abgelaufen – bitte in der App neu verbinden."
        case .cancelled: return "Abgebrochen."
        case .badResponse(let code, let body): return "Spotify-Fehler \(code): \(body.prefix(200))"
        case .message(let text): return text
        }
    }
}

// MARK: - Tokens

struct TokenResponse: Decodable {
    let accessToken: String
    let expiresIn: Int
    let refreshToken: String?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case expiresIn = "expires_in"
        case refreshToken = "refresh_token"
    }
}

enum SpotifyAuth {
    static let callbackScheme = "carlyrics-login"
    static let redirectURI = "carlyrics-login://callback"
    static let scopes = "user-read-currently-playing user-read-playback-state"

    // PKCE: zufälliger Verifier + SHA256-Challenge
    static func makeVerifier() -> String {
        let chars = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return String((0..<64).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    static func makeState() -> String {
        let chars = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<16).map { _ in chars[Int.random(in: 0..<chars.count)] })
    }

    static func challenge(for verifier: String) -> String {
        #if canImport(CryptoKit)
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
        #else
        return verifier
        #endif
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func authorizeURL(clientID: String, challenge: String, state: String) -> URL? {
        var components = URLComponents(string: "https://accounts.spotify.com/authorize")
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: clientID),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "state", value: state),
            URLQueryItem(name: "scope", value: scopes)
        ]
        return components?.url
    }

    static func formBody(_ params: [String: String]) -> Data {
        var allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
        allowed.insert(charactersIn: "-._~")
        let body = params
            .map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value)"
            }
            .joined(separator: "&")
        return Data(body.utf8)
    }

    private static func tokenRequest(_ params: [String: String]) async throws -> TokenResponse {
        guard let url = URL(string: "https://accounts.spotify.com/api/token") else {
            throw CarLyricsError.message("Ungültige URL")
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = formBody(params)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let body = String(data: data, encoding: .utf8) ?? ""
            if status == 400 && body.contains("invalid_grant") {
                throw CarLyricsError.loginExpired
            }
            throw CarLyricsError.badResponse(status, body)
        }
        return try JSONDecoder().decode(TokenResponse.self, from: data)
    }

    /// Tauscht den Code aus dem Login gegen Tokens.
    static func exchange(code: String, verifier: String, clientID: String) async throws -> TokenResponse {
        try await tokenRequest([
            "grant_type": "authorization_code",
            "code": code,
            "redirect_uri": redirectURI,
            "client_id": clientID,
            "code_verifier": verifier
        ])
    }

    /// Liefert einen gültigen Access-Token und erneuert ihn bei Bedarf.
    static func validAccessToken(store: Store) async throws -> String {
        if let token = store.accessToken,
           let expiry = store.accessTokenExpiry,
           expiry.timeIntervalSinceNow > 60 {
            return token
        }
        guard let clientID = store.clientID, !clientID.isEmpty,
              let refresh = store.refreshToken, !refresh.isEmpty else {
            throw CarLyricsError.notLoggedIn
        }
        do {
            let token = try await tokenRequest([
                "grant_type": "refresh_token",
                "refresh_token": refresh,
                "client_id": clientID
            ])
            store.accessToken = token.accessToken
            store.accessTokenExpiry = Date().addingTimeInterval(TimeInterval(token.expiresIn))
            if let newRefresh = token.refreshToken, !newRefresh.isEmpty {
                store.refreshToken = newRefresh
            }
            return token.accessToken
        } catch CarLyricsError.loginExpired {
            store.logout()
            throw CarLyricsError.loginExpired
        }
    }
}

// MARK: - Wiedergabe

struct TrackInfo: Equatable {
    let key: String
    let title: String
    let artist: String        // erster Künstler (für die Lyrics-Suche)
    let allArtists: String    // alle Künstler (für die Anzeige)
    let album: String
    let durationMs: Int
}

struct PlaybackSnapshot {
    let track: TrackInfo
    let progressMs: Int
    let isPlaying: Bool
    let fetchedAt: Date

    /// Aktuelle Position im Song (in Sekunden), hochgerechnet auf `date`.
    func position(at date: Date) -> Double {
        let base = Double(progressMs) / 1000
        guard isPlaying else { return base }
        return base + date.timeIntervalSince(fetchedAt)
    }

    var songStart: Date {
        fetchedAt.addingTimeInterval(-Double(progressMs) / 1000)
    }
}

// JSON-Modelle (alles optional, damit fehlende Felder nichts kaputt machen)
private struct SpotifyArtist: Decodable { let name: String? }
private struct SpotifyAlbum: Decodable { let name: String? }
private struct SpotifyItem: Decodable {
    let id: String?
    let uri: String?
    let name: String?
    let durationMs: Int?
    let artists: [SpotifyArtist]?
    let album: SpotifyAlbum?
    let type: String?

    enum CodingKeys: String, CodingKey {
        case id, uri, name, artists, album, type
        case durationMs = "duration_ms"
    }

    var trackInfo: TrackInfo? {
        guard let name = name, let duration = durationMs, duration > 0 else { return nil }
        if let type = type, type != "track" { return nil }
        let names = (artists ?? []).compactMap { $0.name }.filter { !$0.isEmpty }
        let first = names.first ?? ""
        return TrackInfo(
            key: id ?? uri ?? "\(name)|\(first)",
            title: name,
            artist: first,
            allArtists: names.joined(separator: ", "),
            album: album?.name ?? "",
            durationMs: duration
        )
    }
}

private struct CurrentlyPlayingResponse: Decodable {
    let isPlaying: Bool?
    let progressMs: Int?
    let item: SpotifyItem?

    enum CodingKeys: String, CodingKey {
        case item
        case isPlaying = "is_playing"
        case progressMs = "progress_ms"
    }
}

private struct QueueResponse: Decodable {
    let queue: [SpotifyItem]?
}

enum SpotifyAPI {
    private static func get(_ path: String, token: String) async throws -> (Data, Int) {
        guard let url = URL(string: "https://api.spotify.com/v1" + path) else {
            throw CarLyricsError.message("Ungültige URL")
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        return (data, status)
    }

    /// Was läuft gerade? `nil`, wenn nichts läuft.
    static func currentlyPlaying(token: String) async throws -> PlaybackSnapshot? {
        let (data, status) = try await get("/me/player/currently-playing", token: token)
        let receivedAt = Date()
        if status == 204 || data.isEmpty { return nil }
        guard status == 200 else {
            throw CarLyricsError.badResponse(status, String(data: data, encoding: .utf8) ?? "")
        }
        let decoded = try JSONDecoder().decode(CurrentlyPlayingResponse.self, from: data)
        guard let track = decoded.item?.trackInfo else { return nil }
        return PlaybackSnapshot(
            track: track,
            progressMs: decoded.progressMs ?? 0,
            isPlaying: decoded.isPlaying ?? false,
            fetchedAt: receivedAt
        )
    }

    /// Die nächsten Songs in der Warteschlange (nur Musik, keine Podcasts).
    static func upcoming(token: String, limit: Int) async -> [TrackInfo] {
        guard let result = try? await get("/me/player/queue", token: token),
              result.1 == 200,
              let decoded = try? JSONDecoder().decode(QueueResponse.self, from: result.0) else {
            return []
        }
        return Array((decoded.queue ?? []).compactMap { $0.trackInfo }.prefix(limit))
    }
}
