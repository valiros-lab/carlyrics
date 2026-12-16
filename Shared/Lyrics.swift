import Foundation

struct LyricLine: Codable, Equatable {
    let time: Double   // Sekunden ab Songanfang
    let text: String
}

struct SongLyrics: Codable, Equatable {
    let lines: [LyricLine]   // zeitgenaue Zeilen (leer, wenn es keine gibt)
    let instrumental: Bool

    var isSynced: Bool { !lines.isEmpty }
}

// MARK: - LRC-Parser

enum LRCParser {
    /// Liest LRC-Text wie "[00:12.34] Zeile" in sortierte Zeilen ein.
    static func parse(_ lrc: String) -> [LyricLine] {
        var offset: Double = 0
        var result: [LyricLine] = []

        for rawLine in lrc.components(separatedBy: .newlines) {
            var rest = Substring(rawLine.trimmingCharacters(in: .whitespaces))
            var times: [Double] = []

            while rest.hasPrefix("["), let close = rest.firstIndex(of: "]") {
                let tag = rest[rest.index(after: rest.startIndex)..<close]
                if let time = parseTime(tag) {
                    times.append(time)
                } else if tag.lowercased().hasPrefix("offset:") {
                    let value = tag.dropFirst("offset:".count).trimmingCharacters(in: .whitespaces)
                    offset = (Double(value) ?? 0) / 1000
                }
                rest = rest[rest.index(after: close)...]
            }

            guard !times.isEmpty else { continue }
            let text = cleanText(String(rest))
            for time in times {
                result.append(LyricLine(time: time, text: text))
            }
        }

        // Positives Offset im LRC heißt: Text früher anzeigen.
        return result
            .map { LyricLine(time: max(0, $0.time - offset), text: $0.text) }
            .sorted { $0.time < $1.time }
    }

    /// "mm:ss", "mm:ss.xx" oder "mm:ss.xxx" -> Sekunden
    static func parseTime(_ tag: Substring) -> Double? {
        let parts = tag.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2,
              let minutes = Int(parts[0].trimmingCharacters(in: .whitespaces)),
              let seconds = Double(parts[1].trimmingCharacters(in: .whitespaces)) else {
            return nil
        }
        return Double(minutes) * 60 + seconds
    }

    /// Entfernt Wort-Zeitstempel wie "<00:12.34>" und Leerraum.
    static func cleanText(_ text: String) -> String {
        var output = ""
        var insideTag = false
        for char in text {
            if char == "<" { insideTag = true; continue }
            if char == ">" && insideTag { insideTag = false; continue }
            if !insideTag { output.append(char) }
        }
        return output
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
    }
}

// MARK: - LRCLIB (freie Lyrics-Datenbank)

private struct LRCLibRecord: Decodable {
    let trackName: String?
    let artistName: String?
    let duration: Double?
    let instrumental: Bool?
    let syncedLyrics: String?
}

enum LyricsService {
    private static let userAgent = "CarLyrics/1.0 (private hobby project)"

    /// Holt Lyrics (zuerst aus dem Cache, dann von LRCLIB).
    static func lyrics(for track: TrackInfo) async -> SongLyrics? {
        if let cached = await LyricsCache.shared.lookup(track.key) {
            return cached.lyrics
        }
        let found = await fetch(track)
        await LyricsCache.shared.save(found, for: track.key)
        return found
    }

    private static func fetch(_ track: TrackInfo) async -> SongLyrics? {
        let duration = Double(track.durationMs) / 1000

        // 1) Exakte Suche über Titel, Künstler, Album und Länge
        var exact: [URLQueryItem] = [
            URLQueryItem(name: "track_name", value: track.title),
            URLQueryItem(name: "artist_name", value: track.artist),
            URLQueryItem(name: "duration", value: String(Int(duration.rounded())))
        ]
        if !track.album.isEmpty {
            exact.append(URLQueryItem(name: "album_name", value: track.album))
        }
        if let record: LRCLibRecord = await request("/api/get", exact) {
            if let lyrics = convert(record) { return lyrics }
        }

        // 2) Freie Suche, auch mit bereinigtem Titel ("- Remastered", "(feat. …)")
        let cleanedTitle = clean(track.title)
        let searches: [[URLQueryItem]] = [
            [URLQueryItem(name: "track_name", value: track.title),
             URLQueryItem(name: "artist_name", value: track.artist)],
            [URLQueryItem(name: "track_name", value: cleanedTitle),
             URLQueryItem(name: "artist_name", value: track.artist)],
            [URLQueryItem(name: "q", value: "\(cleanedTitle) \(track.artist)")]
        ]
        for query in searches {
            guard let results: [LRCLibRecord] = await request("/api/search", query), !results.isEmpty else { continue }
            if let best = bestMatch(results, duration: duration), let lyrics = convert(best) {
                return lyrics
            }
        }
        return nil
    }

    private static func bestMatch(_ records: [LRCLibRecord], duration: Double) -> LRCLibRecord? {
        let candidates = records.filter { record in
            let hasLyrics = (record.syncedLyrics?.isEmpty == false) || record.instrumental == true
            let diff = abs((record.duration ?? duration) - duration)
            return hasLyrics && diff <= 4
        }
        return candidates.min { a, b in
            let aSynced = (a.syncedLyrics?.isEmpty == false) ? 0 : 1
            let bSynced = (b.syncedLyrics?.isEmpty == false) ? 0 : 1
            if aSynced != bSynced { return aSynced < bSynced }
            return abs((a.duration ?? duration) - duration) < abs((b.duration ?? duration) - duration)
        }
    }

    private static func convert(_ record: LRCLibRecord) -> SongLyrics? {
        if let synced = record.syncedLyrics, !synced.isEmpty {
            let lines = LRCParser.parse(synced)
            if !lines.isEmpty { return SongLyrics(lines: lines, instrumental: false) }
        }
        if record.instrumental == true {
            return SongLyrics(lines: [], instrumental: true)
        }
        return nil
    }

    static func clean(_ title: String) -> String {
        var result = title
        // alles ab " - " weglassen (z. B. "Song - Remastered 2011", "Song - Live")
        if let range = result.range(of: " - ") {
            result = String(result[..<range.lowerBound])
        }
        // Klammern mit feat./with/Remaster entfernen
        let patterns = ["\\s*[\\(\\[](feat|ft|with|remaster|live|radio edit)[^\\)\\]]*[\\)\\]]"]
        for pattern in patterns {
            result = result.replacingOccurrences(of: pattern, with: "", options: [.regularExpression, .caseInsensitive])
        }
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func request<T: Decodable>(_ path: String, _ query: [URLQueryItem]) async -> T? {
        var components = URLComponents(string: "https://lrclib.net" + path)
        components?.queryItems = query
        guard let url = components?.url else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue(userAgent, forHTTPHeaderField: "Lrclib-Client")
        guard let result = try? await URLSession.shared.data(for: request),
              (result.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONDecoder().decode(T.self, from: result.0)
    }
}

// MARK: - Cache (damit nicht jeder Song immer wieder geladen wird)

actor LyricsCache {
    static let shared = LyricsCache()

    struct Entry: Codable {
        let lyrics: SongLyrics?
        let savedAt: Date
    }

    private var entries: [String: Entry]?
    private let fileURL = Store.shared.containerURL.appendingPathComponent("lyrics-cache.json")

    private func load() -> [String: Entry] {
        if let entries = entries { return entries }
        if let data = try? Data(contentsOf: fileURL),
           let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = decoded
            return decoded
        }
        entries = [:]
        return [:]
    }

    /// Treffer: gefundene Lyrics (immer) oder „nicht gefunden“ (nur 12 Stunden lang).
    func lookup(_ key: String) -> Entry? {
        guard let entry = load()[key] else { return nil }
        if entry.lyrics == nil && entry.savedAt.timeIntervalSinceNow < -12 * 3600 {
            return nil
        }
        return entry
    }

    func save(_ lyrics: SongLyrics?, for key: String) {
        var all = load()
        // Andere Seite (App/Widget) könnte inzwischen auch etwas gespeichert haben
        if let data = try? Data(contentsOf: fileURL),
           let disk = try? JSONDecoder().decode([String: Entry].self, from: data) {
            all.merge(disk) { mine, _ in mine }
        }
        all[key] = Entry(lyrics: lyrics, savedAt: Date())
        if all.count > 300 {
            let oldest = all.sorted { $0.value.savedAt < $1.value.savedAt }.prefix(all.count - 300)
            for (oldKey, _) in oldest { all.removeValue(forKey: oldKey) }
        }
        entries = all
        if let data = try? JSONEncoder().encode(all) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
