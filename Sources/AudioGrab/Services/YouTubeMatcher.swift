import Foundation

/// Finds the right YouTube upload for a Spotify / Apple Music track.
///
/// The old approach took the first search result whose *length* was close enough, which meant any
/// unrelated video of a similar duration could be saved under the song's name. This version looks
/// at several searches, then scores every candidate on title, artist, channel and length, and
/// refuses to guess when nothing fits.
enum YouTubeMatcher {
    struct Candidate: Sendable, Equatable {
        var id: String
        var title: String
        var channel: String
        var duration: Double?
        var position: Int
    }

    struct Match: Sendable {
        var candidate: Candidate
        var score: Double
        /// False for a "best guess" that matched the title and length but not the artist.
        var confident: Bool
        var reasons: [String]
    }

    // MARK: Searching

    /// Several phrasings: the plain "Artist Title" search is the one that finds official uploads.
    static func queries(for track: TrackInfo) -> [String] {
        if track.isFreeText {
            let text = track.title
            return [text, "\(text) official audio", "\(text) topic"]
        }
        let title = stripExtras(track.title)
        guard let artist = track.artists.first, !artist.isEmpty else { return [title] }
        return [
            "\(artist) \(title)",
            "\(artist) \(title) official audio",
            "\(title) \(artist) topic",
        ]
    }

    /// Runs the searches and returns the best-scoring candidate, or nil when none is convincing.
    static func find(
        for track: TrackInfo,
        ytdlp: URL,
        cookies: CookieBrowser,
        onLog: @escaping @Sendable (String) async -> Void
    ) async throws -> Match? {
        var seen: [String: Candidate] = [:]
        var order = 0

        for query in queries(for: track) {
            try Task.checkCancellation()
            await onLog("Searching YouTube: \(query)")
            let found = try await search(query, ytdlp: ytdlp, cookies: cookies, startingAt: order)
            for candidate in found where seen[candidate.id] == nil {
                seen[candidate.id] = candidate
            }
            order += found.count

            let ranked = rank(Array(seen.values), for: track)
            // An official upload with the right length is as good as it gets: stop searching.
            if let best = ranked.first, best.confident, best.score >= 120 {
                await log(ranked, onLog)
                return best
            }
        }

        let ranked = rank(Array(seen.values), for: track)
        await log(ranked, onLog)
        return ranked.first
    }

    private static func log(_ ranked: [Match], _ onLog: @Sendable (String) async -> Void) async {
        if ranked.isEmpty {
            await onLog("No candidate looked like the right song.")
            return
        }
        for match in ranked.prefix(3) {
            let length = match.candidate.duration.map { "\(Int($0))s" } ?? "?"
            await onLog("Candidate (\(Int(match.score))): \(match.candidate.channel) – \(match.candidate.title) [\(length)] \(match.reasons.joined(separator: ", "))")
        }
    }

    private static func search(
        _ query: String, ytdlp: URL, cookies: CookieBrowser, startingAt offset: Int
    ) async throws -> [Candidate] {
        var arguments = [
            "--ignore-config", "--flat-playlist", "--no-warnings",
            "--print", "AGCAND\t%(id)s\t%(duration)s\t%(channel,uploader)s\t%(title)s",
        ]
        if cookies != .none { arguments += ["--cookies-from-browser", cookies.rawValue] }
        arguments += ["--", "ytsearch10:\(query)"]

        var result = try await ProcessRunner.capture(
            executable: ytdlp, arguments: arguments, environment: ToolLocator.environment())
        if cookies != .none, result.status != 0, YTDLP.isCookieProblem(result.output) {
            // The chosen browser's cookies can't be read: searching doesn't need them.
            return try await search(query, ytdlp: ytdlp, cookies: .none, startingAt: offset)
        }
        var candidates: [Candidate] = []
        for line in result.output.split(separator: "\n") where line.hasPrefix("AGCAND\t") {
            let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false).map(String.init)
            guard fields.count == 5, fields[1].count == 11 else { continue }
            candidates.append(Candidate(
                id: fields[1],
                title: fields[4],
                channel: fields[3] == "NA" ? "" : fields[3],
                duration: Double(fields[2]),
                position: offset + candidates.count))
        }
        return candidates
    }

    // MARK: Scoring (pure, so it can be tested without the network)

    /// Words that mark a different version of a song. They only count against a candidate when the
    /// track itself doesn't have them (a track called "Song (Live)" should still match a live upload).
    private static let wrongVersionWords: [String] = [
        "live", "cover", "remix", "sped up", "speed up", "slowed", "reverb", "nightcore", "karaoke",
        "instrumental", "8d", "bass boosted", "reaction", "tutorial", "freestyle", "mashup", "acoustic",
        "full album", "playlist", "extended", "tribute", "parody", "lofi", "lo fi", "piano version",
    ]

    /// Accepted candidates, best first. Anything that doesn't plausibly match the track is dropped.
    static func rank(_ candidates: [Candidate], for track: TrackInfo) -> [Match] {
        let free = track.isFreeText
        let titleTokens = free ? tokens(track.title) : tokens(stripExtras(track.title))
        guard !titleTokens.isEmpty else { return [] }
        let artistPhrases = track.artists.map { tokens($0).joined(separator: " ") }.filter { !$0.isEmpty }
        let trackText = " " + tokens([track.title, track.album ?? ""].joined(separator: " ")).joined(separator: " ") + " "

        var matches: [Match] = []
        for candidate in candidates {
            let candidateTitleTokens = Set(tokens(candidate.title))
            // The song's name has to appear in the video's title. For typed text we don't know which
            // words are the artist, so every word may come from the title or the channel name.
            let searchable = free ? candidateTitleTokens.union(tokens(candidate.channel)) : candidateTitleTokens
            guard titleTokens.allSatisfy({ searchable.contains($0) }) else { continue }

            var score = 40.0
            var reasons = ["title"]
            if free { score += 30; reasons.append("all words") }

            let channelTokens = tokens(candidate.channel)
            let haystack = " " + (channelTokens + tokens(candidate.title)).joined(separator: " ") + " "
            let artistFound = artistPhrases.contains { haystack.contains(" " + $0 + " ") }
            if artistFound { score += 30; reasons.append("artist") }

            let channelText = " " + channelTokens.joined(separator: " ") + " "
            // Typed searches: a channel whose name is part of what was typed is probably the artist's.
            if free, !channelTokens.isEmpty, channelTokens.allSatisfy({ titleTokens.contains($0) }) {
                score += 15; reasons.append("channel named in search")
            }
            if candidate.channel.lowercased().hasSuffix("- topic") {
                score += 35; reasons.append("official Topic channel")
            }
            if artistPhrases.contains(where: { channelText.contains(" " + $0 + " ") }) {
                score += 15; reasons.append("artist's channel")
            }
            if channelText.contains(" vevo ") || channelText.contains(" official ") { score += 5 }

            // Length: the strongest evidence that it's the same recording.
            var durationDelta: Double?
            if let expected = track.durationSeconds, expected > 0 {
                if let actual = candidate.duration {
                    let delta = abs(actual - expected)
                    durationDelta = delta
                    let ratio = delta / expected
                    switch (delta, ratio) {
                    case (...3, _): score += 35; reasons.append("length ±3s")
                    case (_, ...0.02), (...6, _): score += 25; reasons.append("length ±6s")
                    case (_, ...0.05), (...10, _): score += 10; reasons.append("length close")
                    case (_, ...0.08), (...15, _): break
                    default: continue // a different length: a different recording
                    }
                } else {
                    score -= 10 // no length listed, so it can't be checked
                }
            }

            let candidateText = " " + tokens(candidate.title + " " + candidate.channel).joined(separator: " ") + " "
            // For an audio download, the "official audio" upload beats the music video (which often has an intro).
            if candidateText.contains(" audio "), !trackText.contains(" audio ") { score += 10; reasons.append("audio upload") }
            for word in wrongVersionWords {
                let phrase = " " + tokens(word).joined(separator: " ") + " "
                if candidateText.contains(phrase), !trackText.contains(phrase) {
                    score -= 45; reasons.append("looks like a \(word) version")
                }
            }

            // Lyric videos are usually the same recording, but a third-party one shouldn't beat an official upload.
            if (candidateText.contains(" lyrics ") || candidateText.contains(" lyric ")), !trackText.contains(" lyrics ") {
                score -= 10; reasons.append("lyric video")
            }

            let confident = artistFound || artistPhrases.isEmpty
            if confident {
                if score >= 70 { matches.append(Match(candidate: candidate, score: score, confident: true, reasons: reasons)) }
            } else if titleTokens.count >= 2, let delta = durationDelta, delta <= max(4, (track.durationSeconds ?? 0) * 0.02), score >= 60 {
                // A distinctive title with an exact length, from a channel we can't tie to the artist.
                matches.append(Match(candidate: candidate, score: score, confident: false, reasons: reasons + ["artist not confirmed"]))
            }
        }

        // Confident matches always win over guesses; then best score; then search order.
        return matches.sorted {
            if $0.confident != $1.confident { return $0.confident }
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.candidate.position < $1.candidate.position
        }
    }

    // MARK: Naming a match

    /// A clean "title" and "artist" for a video the user searched for by name.
    static func describe(_ candidate: Candidate) -> (title: String, artist: String) {
        var title = candidate.title.components(separatedBy: " | ").first ?? candidate.title
        // Drop "(Official Video)", "[Lyrics]" and similar tags, but keep things like "(feat. X)".
        let noise = ["official", "lyric", "lyrics", "audio", "video", "music", "visualizer", "visualiser", "4k", "hd", "mv", "clip"]
        for pair in [("(", ")"), ("[", "]")] {
            var searchFrom = title.startIndex
            while let open = title[searchFrom...].firstIndex(of: Character(pair.0)),
                  let close = title[open...].firstIndex(of: Character(pair.1)) {
                let inside = tokens(String(title[title.index(after: open)..<close]))
                if !inside.isEmpty, inside.allSatisfy({ noise.contains($0) }) {
                    title.removeSubrange(open...close)
                    searchFrom = title.startIndex
                } else {
                    searchFrom = title.index(after: close)
                }
            }
        }
        title = title.trimmingCharacters(in: .whitespaces)
        var artist = candidate.channel.replacingOccurrences(of: " - Topic", with: "").trimmingCharacters(in: .whitespaces)
        // "Artist - Song": the usual way uploads are titled.
        if let dash = title.range(of: " - ") {
            let left = String(title[..<dash.lowerBound]).trimmingCharacters(in: .whitespaces)
            let right = String(title[dash.upperBound...]).trimmingCharacters(in: .whitespaces)
            if !left.isEmpty, !right.isEmpty { artist = left; title = right }
        }
        return (title.isEmpty ? candidate.title : title, artist)
    }

    // MARK: Text helpers

    /// "Song (feat. X) - Remastered 2011" -> "Song": extras in brackets or after a dash rarely
    /// appear in the upload's title the same way.
    static func stripExtras(_ title: String) -> String {
        var text = title
        for pair in [("(", ")"), ("[", "]")] {
            while let open = text.firstIndex(of: Character(pair.0)),
                  let close = text[open...].firstIndex(of: Character(pair.1)) {
                text.removeSubrange(open...close)
            }
        }
        if let dash = text.range(of: " - ") { text = String(text[..<dash.lowerBound]) }
        let cleaned = text.trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? title : cleaned
    }

    /// Lowercase words with accents removed, so "Beyoncé" and "BEYONCE" compare equal.
    static func tokens(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
            .lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }
}
