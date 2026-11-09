import Foundation

enum ResolveError: LocalizedError {
    case unsupported(String)
    case unreadable(String)
    case http(Int)

    var errorDescription: String? {
        switch self {
        case .unsupported(let message), .unreadable(let message):
            return message
        case .http(let code):
            return "The server answered with HTTP \(code)."
        }
    }
}

/// Reads track details from Spotify and Apple Music links — no API keys needed.
enum MetadataResolver {
    static func resolve(_ url: URL, platform: Platform) async throws -> ResolvedCollection {
        switch platform {
        case .spotify:
            return try await SpotifyResolver.resolve(url)
        case .appleMusic:
            return try await AppleMusicResolver.resolve(url)
        default:
            throw ResolveError.unsupported("\(platform.displayName) links are downloaded directly.")
        }
    }

    /// Playlist entries from Spotify lack artwork; fetch it per track just before downloading.
    static func enrich(_ track: TrackInfo) async -> TrackInfo {
        guard track.spotifyID != nil else { return track }
        return await SpotifyResolver.enrich(track)
    }
}

// MARK: - Spotify

/// Uses the public embed pages (open.spotify.com/embed/...), which carry the
/// track list as JSON in a `__NEXT_DATA__` script tag.
private enum SpotifyResolver {
    private static let kinds = ["track", "album", "playlist", "artist"]

    static func resolve(_ url: URL) async throws -> ResolvedCollection {
        var parsed = parse(url)
        if parsed == nil {
            // spotify.link short links: follow the redirect, or find the real link in the page.
            let (html, finalURL) = try await HTTP.text(url)
            parsed = finalURL.flatMap { parse($0) } ?? firstSpotifyLink(in: html)
        }
        guard let target = parsed else {
            throw ResolveError.unsupported("Use a link to a Spotify track, album or playlist.")
        }
        let (kind, id) = target

        let entity = try await fetchEntity(kind: kind, id: id)
        let name = entity.name ?? "Spotify"

        if kind == "track" {
            let track = TrackInfo(
                title: name,
                artists: entity.artists,
                year: entity.year,
                durationSeconds: entity.durationSeconds,
                artworkURL: entity.largestImage,
                spotifyID: id)
            return ResolvedCollection(kind: .track, name: name, tracks: [track])
        }

        let isAlbum = kind == "album"
        let cover = entity.largestImage
        let year = entity.year
        var tracks: [TrackInfo] = []
        for item in entity.trackList {
            guard let title = item["title"] as? String, !title.isEmpty else { continue }
            let duration = (item["duration"] as? NSNumber).map { $0.doubleValue / 1000 }
            let trackID = (item["uri"] as? String).flatMap { $0.split(separator: ":").last.map(String.init) }
            tracks.append(TrackInfo(
                title: title,
                artists: (item["subtitle"] as? String).map { [$0] } ?? [],
                album: isAlbum ? name : nil,
                albumArtist: isAlbum ? entity.subtitle : nil,
                trackNumber: isAlbum ? tracks.count + 1 : nil,
                year: isAlbum ? year : nil,
                durationSeconds: duration,
                artworkURL: isAlbum ? cover : nil,
                spotifyID: isAlbum ? nil : trackID))
        }
        guard !tracks.isEmpty else {
            throw ResolveError.unreadable("Couldn't find any tracks behind this Spotify link.")
        }
        return ResolvedCollection(kind: isAlbum ? .album : .playlist, name: name, tracks: tracks)
    }

    static func enrich(_ track: TrackInfo) async -> TrackInfo {
        guard let id = track.spotifyID,
              let entity = try? await fetchEntity(kind: "track", id: id) else { return track }
        var enriched = track
        if !entity.artists.isEmpty { enriched.artists = entity.artists }
        enriched.artworkURL = enriched.artworkURL ?? entity.largestImage
        enriched.year = enriched.year ?? entity.year
        return enriched
    }

    private static func fetchEntity(kind: String, id: String) async throws -> Entity {
        let url = URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")!
        let (html, _) = try await HTTP.text(url)
        guard let json = HTML.scripts(in: html, whereTagContains: "__NEXT_DATA__").first,
              let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
              let props = root["props"] as? [String: Any],
              let pageProps = props["pageProps"] as? [String: Any],
              let state = pageProps["state"] as? [String: Any],
              let data = state["data"] as? [String: Any],
              let entity = data["entity"] as? [String: Any] else {
            throw ResolveError.unreadable("Spotify's page format changed — AudioGrab couldn't read this link.")
        }
        return Entity(raw: entity)
    }

    /// Accepts open.spotify.com/track/ID, /intl-de/album/ID, /embed/playlist/ID, ...
    private static func parse(_ url: URL) -> (String, String)? {
        guard url.host?.lowercased().hasSuffix("spotify.com") == true else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        for (index, part) in parts.enumerated() where kinds.contains(part) && index + 1 < parts.count {
            return (part, parts[index + 1])
        }
        return nil
    }

    private static func firstSpotifyLink(in html: String) -> (String, String)? {
        let pattern = #"open\.spotify\.com/(?:intl-[a-zA-Z-]+/)?(track|album|playlist|artist)/([A-Za-z0-9]{22})"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let kind = Range(match.range(at: 1), in: html),
              let id = Range(match.range(at: 2), in: html) else { return nil }
        return (String(html[kind]), String(html[id]))
    }

    /// The `entity` object of an embed page. Read loosely so small format changes don't break it.
    private struct Entity {
        let raw: [String: Any]

        var name: String? { raw["name"] as? String ?? raw["title"] as? String }

        var subtitle: String? { raw["subtitle"] as? String }

        var artists: [String] {
            (raw["artists"] as? [[String: Any]])?.compactMap { $0["name"] as? String } ?? []
        }

        var durationSeconds: Double? {
            guard let millis = (raw["duration"] as? NSNumber)?.doubleValue, millis > 0 else { return nil }
            return millis / 1000
        }

        var year: String? {
            ((raw["releaseDate"] as? [String: Any])?["isoString"] as? String).map { String($0.prefix(4)) }
        }

        var trackList: [[String: Any]] { raw["trackList"] as? [[String: Any]] ?? [] }

        var largestImage: URL? {
            let visual = raw["visualIdentity"] as? [String: Any]
            let images = visual?["image"] as? [[String: Any]] ?? []
            let widest = images.max {
                (($0["maxWidth"] as? NSNumber)?.doubleValue ?? 0) < (($1["maxWidth"] as? NSNumber)?.doubleValue ?? 0)
            }
            return (widest?["url"] as? String).flatMap { URL(string: $0) }
        }
    }
}

// MARK: - Apple Music

/// Songs and albums come from the public iTunes Lookup API. Playlists are read from
/// the schema.org data in the playlist page, then looked up in batches.
private enum AppleMusicResolver {
    private struct ListedSong {
        var id: String?
        var title: String
        var duration: Double?
    }

    static func resolve(_ url: URL) async throws -> ResolvedCollection {
        let parts = url.pathComponents.filter { $0 != "/" }
        let country = parts.first.flatMap { $0.count == 2 ? $0.lowercased() : nil } ?? "us"
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []

        // album/.../123?i=456 points at a single song on that album.
        if let songID = query.first(where: { $0.name == "i" })?.value, isNumeric(songID) {
            return try await song(id: songID, country: country)
        }

        if parts.contains("song") || parts.contains("music-video"), let id = numericID(in: parts) {
            return try await song(id: id, country: country)
        }
        if parts.contains("album"), let id = numericID(in: parts) {
            return try await album(id: id, country: country)
        }
        if parts.contains("playlist") {
            return try await playlist(url: url, country: country)
        }
        throw ResolveError.unsupported("Use a link to an Apple Music song, album or playlist.")
    }

    private static func song(id: String, country: String) async throws -> ResolvedCollection {
        guard let item = try await lookup(ids: [id], country: country).first(where: { $0.trackName != nil }) else {
            throw ResolveError.unreadable("Apple Music doesn't list this song in the \(country.uppercased()) store.")
        }
        let track = makeTrack(item, albumArtist: nil)
        return ResolvedCollection(kind: .track, name: track.title, tracks: [track])
    }

    private static func album(id: String, country: String) async throws -> ResolvedCollection {
        let results = try await lookup(ids: [id], country: country, entity: "song")
        guard let collection = results.first(where: { $0.wrapperType == "collection" }) else {
            throw ResolveError.unreadable("Apple Music doesn't list this album in the \(country.uppercased()) store.")
        }
        let tracks = results
            .filter { $0.wrapperType == "track" && $0.trackName != nil }
            .sorted { ($0.discNumber ?? 1, $0.trackNumber ?? 0) < ($1.discNumber ?? 1, $1.trackNumber ?? 0) }
            .map { makeTrack($0, albumArtist: collection.artistName) }
        return ResolvedCollection(kind: .album, name: collection.collectionName ?? "Apple Music Album", tracks: tracks)
    }

    private static func playlist(url: URL, country: String) async throws -> ResolvedCollection {
        let (html, _) = try await HTTP.text(url)
        for json in HTML.scripts(in: html, whereTagContains: "application/ld+json") {
            guard let object = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
                  let entries = object["track"] as? [[String: Any]], !entries.isEmpty else { continue }

            let name = object["name"] as? String ?? "Apple Music Playlist"
            let listed: [ListedSong] = entries.map { entry in
                let link = (entry["url"] as? String).flatMap { URL(string: $0) }
                return ListedSong(
                    id: link.flatMap { numericID(in: $0.pathComponents) },
                    title: entry["name"] as? String ?? "Unknown",
                    duration: (entry["duration"] as? String).flatMap { parseISODuration($0) })
            }

            var details: [String: ITunesItem] = [:]
            let ids = listed.compactMap { $0.id }
            for start in stride(from: 0, to: ids.count, by: 100) {
                let batch = Array(ids[start..<min(start + 100, ids.count)])
                for item in (try? await lookup(ids: batch, country: country)) ?? [] {
                    if let trackID = item.trackId { details[String(trackID)] = item }
                }
            }

            let tracks = listed.map { entry -> TrackInfo in
                if let id = entry.id, let item = details[id] { return makeTrack(item, albumArtist: nil) }
                return TrackInfo(title: entry.title, artists: [], durationSeconds: entry.duration)
            }
            return ResolvedCollection(kind: .playlist, name: name, tracks: tracks)
        }
        throw ResolveError.unreadable("Couldn't read the songs in this Apple Music playlist.")
    }

    private static func lookup(ids: [String], country: String, entity: String? = nil) async throws -> [ITunesItem] {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        var items = [
            URLQueryItem(name: "id", value: ids.joined(separator: ",")),
            URLQueryItem(name: "country", value: country),
        ]
        if let entity {
            items += [URLQueryItem(name: "entity", value: entity), URLQueryItem(name: "limit", value: "200")]
        }
        components.queryItems = items
        let (data, _) = try await HTTP.data(components.url!)
        return try JSONDecoder().decode(ITunesResponse.self, from: data).results
    }

    private static func makeTrack(_ item: ITunesItem, albumArtist: String?) -> TrackInfo {
        // Artwork URLs end in .../100x100bb.jpg; ask for a bigger rendition.
        let artwork = item.artworkUrl100
            .map { $0.replacingOccurrences(of: "100x100bb", with: "1000x1000bb") }
            .flatMap { URL(string: $0) }
        return TrackInfo(
            title: item.trackName ?? "Unknown",
            artists: item.artistName.map { [$0] } ?? [],
            album: item.collectionName,
            albumArtist: albumArtist,
            trackNumber: item.trackNumber,
            discNumber: (item.discCount ?? 1) > 1 ? item.discNumber : nil,
            year: item.releaseDate.map { String($0.prefix(4)) },
            durationSeconds: item.trackTimeMillis.map { Double($0) / 1000 },
            artworkURL: artwork)
    }

    private static func isNumeric(_ text: String) -> Bool {
        !text.isEmpty && text.allSatisfy(\.isNumber)
    }

    /// The last path component that is an ID (old links prefix it with "id").
    private static func numericID(in parts: [String]) -> String? {
        parts
            .map { $0.hasPrefix("id") ? String($0.dropFirst(2)) : $0 }
            .last { isNumeric($0) }
    }

    /// "PT3M38S" -> 218
    private static func parseISODuration(_ text: String) -> Double? {
        guard let timePart = text.firstIndex(of: "T") else { return nil }
        var total = 0.0
        var number = ""
        for character in text[text.index(after: timePart)...] {
            if character.isNumber || character == "." {
                number.append(character)
                continue
            }
            let value = Double(number) ?? 0
            number = ""
            switch character {
            case "H": total += value * 3600
            case "M": total += value * 60
            case "S": total += value
            default: break
            }
        }
        return total > 0 ? total : nil
    }

    private struct ITunesResponse: Decodable { let results: [ITunesItem] }

    private struct ITunesItem: Decodable {
        let wrapperType: String?
        let trackId: Int?
        let trackName: String?
        let artistName: String?
        let collectionName: String?
        let trackNumber: Int?
        let discNumber: Int?
        let discCount: Int?
        let trackTimeMillis: Int?
        let releaseDate: String?
        let artworkUrl100: String?
    }
}

// MARK: - Helpers

enum HTTP {
    private static let userAgent =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.4 Safari/605.1.15"

    static func data(_ url: URL) async throws -> (Data, URL?) {
        var request = URLRequest(url: url, timeoutInterval: 25)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("en-US,en;q=0.9", forHTTPHeaderField: "Accept-Language")
        let (body, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw ResolveError.http(http.statusCode)
        }
        return (body, response.url)
    }

    static func text(_ url: URL) async throws -> (String, URL?) {
        let (body, finalURL) = try await Self.data(url)
        return (String(decoding: body, as: UTF8.self), finalURL)
    }
}

enum HTML {
    /// Contents of every `<script ...>` whose opening tag contains `marker`.
    static func scripts(in html: String, whereTagContains marker: String) -> [String] {
        var results: [String] = []
        var cursor = html.startIndex
        while let open = html.range(of: "<script", range: cursor..<html.endIndex),
              let tagEnd = html.range(of: ">", range: open.upperBound..<html.endIndex),
              let close = html.range(of: "</script>", range: tagEnd.upperBound..<html.endIndex) {
            if html[open.lowerBound..<tagEnd.upperBound].contains(marker) {
                results.append(String(html[tagEnd.upperBound..<close.lowerBound]))
            }
            cursor = close.upperBound
        }
        return results
    }
}
