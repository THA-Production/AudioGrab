import Foundation

/// Song details read from a Spotify or Apple Music link.
struct TrackInfo: Hashable, Sendable {
    var title: String
    var artists: [String]
    var album: String?
    var albumArtist: String?
    var trackNumber: Int?
    var discNumber: Int?
    var year: String?
    var durationSeconds: Double?
    var artworkURL: URL?
    var spotifyID: String?

    var artistLine: String { artists.joined(separator: ", ") }

    var displayName: String { artists.isEmpty ? title : "\(artistLine) - \(title)" }

    /// What we type into YouTube search to find this song.
    var searchQuery: String {
        guard let primary = artists.first, !primary.isEmpty else { return title }
        return "\(primary) - \(title) audio"
    }

    /// ffmpeg `-metadata` key/value pairs.
    var tags: [(key: String, value: String)] {
        var tags: [(key: String, value: String)] = [("title", title)]
        if !artists.isEmpty { tags.append(("artist", artistLine)) }
        if let album { tags.append(("album", album)) }
        if let albumArtist { tags.append(("album_artist", albumArtist)) }
        if let trackNumber { tags.append(("track", String(trackNumber))) }
        if let discNumber { tags.append(("disc", String(discNumber))) }
        if let year { tags.append(("date", year)) }
        return tags
    }
}

/// The result of reading a Spotify / Apple Music link.
struct ResolvedCollection: Sendable {
    enum Kind: Sendable { case track, album, playlist }

    var kind: Kind
    var name: String
    var tracks: [TrackInfo]
}
