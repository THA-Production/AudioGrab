import Foundation

/// Rewrites tags (and optionally the cover) of a matched Spotify / Apple Music track,
/// so the file says "Artist – Title" instead of whatever the YouTube upload was called.
enum Tagger {
    /// Returns a warning if tagging failed; the audio file is left untouched in that case.
    static func apply(_ track: TrackInfo, to file: URL, ffmpeg: URL, artwork: URL?) async -> String? {
        let ext = file.pathExtension.lowercased()
        let canHoldCover = ["mp3", "m4a", "flac"].contains(ext)

        var cover: URL?
        if let artwork, canHoldCover {
            cover = try? await download(artwork)
        }
        defer {
            if let cover { try? FileManager.default.removeItem(at: cover) }
        }

        let temp = file.deletingPathExtension().appendingPathExtension("agtag").appendingPathExtension(ext)
        var args = ["-hide_banner", "-loglevel", "error", "-nostdin", "-y", "-i", file.path]
        if let cover {
            args += ["-i", cover.path,
                     "-map", "0:a", "-map", "1:v", "-c", "copy",
                     "-disposition:v:0", "attached_pic",
                     "-map_metadata", "-1"]
            if ext == "mp3" {
                args += ["-metadata:s:v", "title=Album cover", "-metadata:s:v", "comment=Cover (front)"]
            }
        } else if canHoldCover {
            // Keep any cover yt-dlp already embedded.
            args += ["-map", "0", "-c", "copy"]
        } else {
            // Ogg/Opus and WAV can't carry the cover stream through ffmpeg.
            args += ["-map", "0:a", "-c", "copy"]
        }
        for tag in track.tags {
            args += ["-metadata", "\(tag.key)=\(tag.value)"]
        }
        if ext == "mp3" {
            args += ["-id3v2_version", "3"]
        }
        args.append(temp.path)

        do {
            let result = try await ProcessRunner.capture(
                executable: ffmpeg, arguments: args, environment: ToolLocator.environment())
            guard result.status == 0 else {
                try? FileManager.default.removeItem(at: temp)
                return result.output.isEmpty ? "ffmpeg exited with code \(result.status)" : result.output
            }
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
            return nil
        } catch {
            try? FileManager.default.removeItem(at: temp)
            return error.localizedDescription
        }
    }

    private static func download(_ url: URL) async throws -> URL {
        let (data, response) = try await URLSession.shared.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode == 200, data.count > 1_000 else {
            throw URLError(.badServerResponse)
        }
        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("audiograb-cover-\(UUID().uuidString).jpg")
        try data.write(to: destination)
        return destination
    }
}

enum FileNamer {
    /// Makes a string safe to use as a file or folder name.
    static func sanitize(_ name: String) -> String {
        var cleaned = name
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .components(separatedBy: .controlCharacters)
            .joined()
            .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ".")))
        if cleaned.count > 150 {
            cleaned = String(cleaned.prefix(150)).trimmingCharacters(in: .whitespaces)
        }
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    /// yt-dlp output templates treat `%` specially.
    static func escapeTemplate(_ text: String) -> String {
        text.replacingOccurrences(of: "%", with: "%%")
    }
}
