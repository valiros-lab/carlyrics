import Foundation

/// Ein „Bild“ des Widgets zu einem bestimmten Zeitpunkt.
struct LyricsFrame: Equatable {
    enum Kind: String {
        case lyrics        // normale Zeile
        case intro         // Song läuft, erste Zeile kommt noch
        case noLyrics      // keine zeitgenauen Lyrics gefunden
        case instrumental  // Song ohne Text
        case paused        // Spotify pausiert
        case idle          // nichts läuft
        case needsLogin    // nicht verbunden / Login abgelaufen
        case error         // Netzwerk o. Ä.
        case stale         // Vorhersage zu Ende, bitte aktualisieren
    }

    var date: Date
    var kind: Kind
    var title: String
    var artist: String
    var previous: String?
    var current: String
    var next: String?
}

struct PlannedSong {
    let track: TrackInfo
    let lyrics: SongLyrics?

    var duration: Double { Double(track.durationMs) / 1000 }
}

enum LyricsSchedule {
    static let breakSymbol = "♪"

    static func display(_ text: String) -> String {
        text.isEmpty ? breakSymbol : text
    }

    /// Baut die Zeitleiste: ab `songStart` laufen die Songs nacheinander (aktueller Song + Warteschlange).
    static func frames(now: Date,
                       songStart: Date,
                       songs: [PlannedSong],
                       leadTime: Double,
                       maxFrames: Int = 400) -> [LyricsFrame] {
        var frames: [LyricsFrame] = []
        var start = songStart

        for song in songs {
            let end = start.addingTimeInterval(song.duration)
            defer { start = end }
            if end <= now { continue }

            let title = song.track.title
            let artist = song.track.allArtists
            let lines = song.lyrics?.lines ?? []

            if lines.isEmpty {
                let instrumental = song.lyrics?.instrumental == true
                frames.append(LyricsFrame(
                    date: start,
                    kind: instrumental ? .instrumental : .noLyrics,
                    title: title, artist: artist,
                    previous: nil,
                    current: instrumental ? "🎸 Instrumental" : "Keine Lyrics gefunden",
                    next: nil))
                continue
            }

            frames.append(LyricsFrame(
                date: start, kind: .intro, title: title, artist: artist,
                previous: nil, current: breakSymbol, next: display(lines[0].text)))

            for (index, line) in lines.enumerated() {
                let shown = start.addingTimeInterval(line.time - leadTime)
                if shown >= end { break }
                frames.append(LyricsFrame(
                    date: max(shown, start),
                    kind: .lyrics, title: title, artist: artist,
                    previous: index > 0 ? display(lines[index - 1].text) : nil,
                    current: display(line.text),
                    next: index + 1 < lines.count ? display(lines[index + 1].text) : nil))
            }
        }

        return normalize(frames, now: now, maxFrames: maxFrames)
    }

    /// Sortiert, entfernt Vergangenes (bis auf den aktuellen Stand) und doppelte Zeitpunkte.
    static func normalize(_ input: [LyricsFrame], now: Date, maxFrames: Int) -> [LyricsFrame] {
        guard !input.isEmpty else { return [] }

        // stabil nach Zeit sortieren (bei gleicher Zeit gewinnt die spätere Zeile)
        let sorted = input.enumerated()
            .sorted { a, b in
                a.element.date == b.element.date ? a.offset < b.offset : a.element.date < b.element.date
            }
            .map { $0.element }

        var result: [LyricsFrame] = []
        var currentFrame: LyricsFrame?
        for frame in sorted {
            if frame.date <= now {
                currentFrame = frame
            } else {
                if let last = result.last, last.date == frame.date {
                    result[result.count - 1] = frame
                } else {
                    result.append(frame)
                }
            }
        }
        if var first = currentFrame {
            first.date = now
            result.insert(first, at: 0)
        }
        return Array(result.prefix(maxFrames))
    }

    static func single(_ kind: LyricsFrame.Kind, now: Date, title: String = "CarLyrics",
                       artist: String = "", message: String, next: String? = nil) -> [LyricsFrame] {
        [LyricsFrame(date: now, kind: kind, title: title, artist: artist,
                     previous: nil, current: message, next: next)]
    }
}

/// Holt alles, was das Widget braucht, und baut daraus die Zeitleiste.
enum LyricsPlanner {
    struct Plan {
        let frames: [LyricsFrame]
        let reloadAt: Date
    }

    static func makePlan(now: Date = Date(), store: Store = .shared, upcomingCount: Int = 3) async -> Plan {
        let token: String
        do {
            token = try await SpotifyAuth.validAccessToken(store: store)
        } catch CarLyricsError.notLoggedIn {
            let message = store.isShared
                ? "Öffne CarLyrics und verbinde Spotify"
                : "Widget-Code fehlt – siehe App"
            return Plan(frames: LyricsSchedule.single(.needsLogin, now: now, message: message),
                        reloadAt: now.addingTimeInterval(30 * 60))
        } catch CarLyricsError.loginExpired {
            return Plan(frames: LyricsSchedule.single(.needsLogin, now: now,
                                                      message: "Spotify-Login abgelaufen – App öffnen"),
                        reloadAt: now.addingTimeInterval(30 * 60))
        } catch {
            return Plan(frames: LyricsSchedule.single(.error, now: now, message: "Keine Verbindung", next: "Tippe ↻"),
                        reloadAt: now.addingTimeInterval(5 * 60))
        }

        async let playbackTask = SpotifyAPI.currentlyPlaying(token: token)
        async let queueTask = SpotifyAPI.upcoming(token: token, limit: upcomingCount)

        let playback: PlaybackSnapshot?
        do {
            playback = try await playbackTask
        } catch {
            _ = await queueTask
            return Plan(frames: LyricsSchedule.single(.error, now: now, message: "Spotify nicht erreichbar", next: "Tippe ↻"),
                        reloadAt: now.addingTimeInterval(5 * 60))
        }
        let queue = await queueTask

        guard let snapshot = playback else {
            return Plan(frames: LyricsSchedule.single(.idle, now: now, message: "Gerade läuft nichts auf Spotify", next: "Tippe ↻"),
                        reloadAt: now.addingTimeInterval(15 * 60))
        }

        guard snapshot.isPlaying else {
            let lyrics = await LyricsService.lyrics(for: snapshot.track)
            let position = snapshot.position(at: now)
            let line = lyrics?.lines.last { $0.time <= position }
            return Plan(frames: LyricsSchedule.single(.paused, now: now,
                                                      title: snapshot.track.title,
                                                      artist: snapshot.track.allArtists,
                                                      message: "⏸ Pausiert",
                                                      next: line.map { LyricsSchedule.display($0.text) }),
                        reloadAt: now.addingTimeInterval(10 * 60))
        }

        // Lyrics für aktuellen Song + Warteschlange parallel laden
        let tracks = [snapshot.track] + queue
        var lyricsByIndex: [Int: SongLyrics] = [:]
        await withTaskGroup(of: (Int, SongLyrics?).self) { group in
            for (index, track) in tracks.enumerated() {
                group.addTask {
                    let lyrics = await LyricsService.lyrics(for: track)
                    return (index, lyrics)
                }
            }
            for await (index, lyrics) in group {
                if let lyrics = lyrics { lyricsByIndex[index] = lyrics }
            }
        }

        let songs = tracks.enumerated().map { PlannedSong(track: $0.element, lyrics: lyricsByIndex[$0.offset]) }
        let songStart = snapshot.songStart
        var frames = LyricsSchedule.frames(now: now, songStart: songStart, songs: songs, leadTime: store.leadTime)

        // Nach dem letzten vorhergesagten Song: Hinweis zum Aktualisieren
        let planEnd = songs.reduce(songStart) { $0.addingTimeInterval($1.duration) }
        if planEnd > now {
            frames.append(LyricsFrame(date: planEnd, kind: .stale, title: "CarLyrics", artist: "",
                                      previous: nil, current: "Tippe ↻ zum Aktualisieren", next: nil))
        }
        if frames.isEmpty {
            frames = LyricsSchedule.single(.idle, now: now, message: "Gerade läuft nichts auf Spotify", next: "Tippe ↻")
        }

        // Neu synchronisieren, sobald der aktuelle Song vorbei ist (iOS entscheidet, wann genau)
        let currentEnd = songStart.addingTimeInterval(Double(snapshot.track.durationMs) / 1000)
        let reloadAt = max(currentEnd.addingTimeInterval(2), now.addingTimeInterval(30))
        return Plan(frames: frames, reloadAt: reloadAt)
    }
}
