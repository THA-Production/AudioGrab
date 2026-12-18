import Foundation

enum Stem: String, CaseIterable, Sendable {
    case vocals, drums, bass, other

    var label: String {
        switch self {
        case .vocals: "Vocals"
        case .drums: "Drums"
        case .bass: "Bass"
        case .other: "Other"
        }
    }
}

enum StemError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

/// Splits one audio file into vocals, drums, bass and other (plus an instrumental).
enum StemSeparator {
    struct Options: Sendable {
        var format: AudioFormat
        var mp3Quality: MP3Quality
        var includeInstrumental: Bool
        /// Put the original song inside the stems folder, next to the stems.
        var moveOriginal: Bool
        /// Copy the original into the stems folder instead of moving it (for files the user dropped in).
        var copyInsteadOfMove = false
        /// Where the "(Stems)" folder goes. Default: next to the original.
        var outputParent: URL?
        var ffmpeg: URL
    }

    struct Result: Sendable {
        /// The folder holding the stems (and, when asked, the original song).
        var folder: URL
        /// Where the original song is now (it moves when `moveOriginal` is on).
        var original: URL
    }

    /// Writes the stems to a "<song> (Stems)" folder next to the original file.
    static func separate(
        _ input: URL,
        options: Options,
        onProgress: @escaping @Sendable (_ fraction: Double?, _ note: String) async -> Void,
        onLog: @escaping @Sendable (String) async -> Void
    ) async throws -> Result {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: input.path) else {
            throw StemError.message("The audio file is missing: \(input.lastPathComponent)")
        }
        let baseName = input.deletingPathExtension().lastPathComponent
        let work = fileManager.temporaryDirectory.appendingPathComponent("audiograb-stems-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fileManager.removeItem(at: work) }

        // 1. Demucs does the actual separation. Stems stay lossless until the final conversion.
        await onProgress(nil, "Starting the separation engine…")
        let env = StemEngine.environment(ffmpegDirectory: options.ffmpeg.deletingLastPathComponent())
        let python = StemEngine.python
        let arguments = [
            "-m", "demucs.separate", "-n", "htdemucs", "-d", "cpu", "--float32",
            "--filename", "{stem}.{ext}", "-o", work.path, input.path,
        ]
        await onLog("$ python " + arguments.joined(separator: " "))
        let tail = Tail()
        let status = try await ProcessRunner.run(executable: python, arguments: arguments, environment: env) { line, _ in
            if let percent = percent(in: line) {
                // Separation is about 90% of the work; the conversion afterwards is the rest.
                await onProgress(Double(percent) / 100 * 0.9, "Splitting… \(percent)%")
            } else {
                let text = line.trimmingCharacters(in: .whitespaces)
                if !text.isEmpty, !text.contains("UserWarning"), !text.hasPrefix("warnings.warn") {
                    await tail.add(text)
                    await onLog(text)
                }
            }
        }
        guard status == 0 else {
            throw StemError.message("Stem separation failed (code \(status)). " + (await tail.text))
        }

        let stemDirectory = work.appendingPathComponent("htdemucs", isDirectory: true)
        for stem in Stem.allCases {
            guard fileManager.fileExists(atPath: stemDirectory.appendingPathComponent("\(stem.rawValue).wav").path) else {
                throw StemError.message("The \(stem.label) stem wasn't produced.")
            }
        }

        // 2. Convert to the user's format, into a folder beside the song.
        // Splitting a song again: its original is already inside its stems folder, so reuse that folder.
        let folderName = FileNamer.sanitize("\(baseName) (Stems)")
        let parent = options.outputParent ?? input.deletingLastPathComponent()
        let output = parent.lastPathComponent == folderName
            ? parent
            : parent.appendingPathComponent(folderName, isDirectory: true)
        try fileManager.createDirectory(at: output, withIntermediateDirectories: true)

        var jobs: [(label: String, inputs: [URL])] = Stem.allCases.map {
            ($0.label, [stemDirectory.appendingPathComponent("\($0.rawValue).wav")])
        }
        if options.includeInstrumental {
            jobs.append(("Instrumental", [Stem.drums, .bass, .other].map { stemDirectory.appendingPathComponent("\($0.rawValue).wav") }))
        }

        for (index, job) in jobs.enumerated() {
            try Task.checkCancellation()
            await onProgress(0.9 + 0.1 * Double(index) / Double(jobs.count), "Saving \(job.label)…")
            let destination = output.appendingPathComponent(job.label).appendingPathExtension(fileExtension(for: options.format))
            try await convert(job.inputs, to: destination, title: "\(baseName) (\(job.label))", album: baseName, options: options, onLog: onLog)
        }

        // Only once every stem is saved: a failed or cancelled split never moves the original.
        var original = input
        if options.moveOriginal, input.deletingLastPathComponent().standardizedFileURL != output.standardizedFileURL {
            let destination = output.appendingPathComponent(input.lastPathComponent)
            if fileManager.fileExists(atPath: destination.path) {
                await onLog("Left the original where it was: \(destination.lastPathComponent) already exists in the stems folder.")
            } else if options.copyInsteadOfMove {
                do {
                    try fileManager.copyItem(at: input, to: destination)
                    await onLog("Copied the original into \(output.lastPathComponent)")
                } catch {
                    await onLog("Couldn't copy the original into the stems folder: \(error.localizedDescription)")
                }
            } else {
                do {
                    try fileManager.moveItem(at: input, to: destination)
                    original = destination
                    await onLog("Moved the original into \(output.lastPathComponent)")
                } catch {
                    await onLog("Couldn't move the original into the stems folder: \(error.localizedDescription)")
                }
            }
        }
        await onProgress(1, "Done")
        return Result(folder: output, original: original)
    }

    // MARK: Helpers

    private static func fileExtension(for format: AudioFormat) -> String {
        format == .original ? "flac" : format.rawValue // stems have no "original" format, so keep them lossless
    }

    private static func codecArguments(_ options: Options) -> [String] {
        switch options.format {
        case .mp3:
            switch options.mp3Quality {
            case .best: return ["-c:a", "libmp3lame", "-q:a", "0"]
            default: return ["-c:a", "libmp3lame", "-b:a", options.mp3Quality.ytdlpValue.lowercased()]
            }
        case .m4a: return ["-c:a", "aac", "-b:a", "256k"]
        case .opus: return ["-c:a", "libopus", "-b:a", "160k"]
        case .flac, .original: return ["-c:a", "flac", "-sample_fmt", "s32"]
        case .wav: return ["-c:a", "pcm_s24le"]
        }
    }

    private static func convert(
        _ inputs: [URL], to destination: URL, title: String, album: String,
        options: Options, onLog: @escaping @Sendable (String) async -> Void
    ) async throws {
        var arguments = ["-v", "error", "-y"]
        for input in inputs { arguments += ["-i", input.path] }
        if inputs.count > 1 {
            // The instrumental is everything except the vocals, added together.
            arguments += ["-filter_complex", "amix=inputs=\(inputs.count):normalize=0,alimiter=limit=0.98"]
        }
        arguments += ["-vn"] + codecArguments(options)
        arguments += ["-metadata", "title=\(title)", "-metadata", "album=\(album)", destination.path]

        let tail = Tail()
        let status = try await ProcessRunner.run(
            executable: options.ffmpeg, arguments: arguments, environment: ToolLocator.environment()
        ) { line, _ in await tail.add(line) }
        guard status == 0 else {
            await onLog("ffmpeg " + arguments.joined(separator: " "))
            throw StemError.message("Couldn't save \(destination.lastPathComponent). " + (await tail.text))
        }
    }

    /// Pulls the "45%" out of one of Demucs's progress-bar lines.
    private static func percent(in line: String) -> Int? {
        guard let bar = line.firstIndex(of: "|"), line[..<bar].contains("%") else { return nil }
        let digits = line[..<bar].filter { $0.isNumber }
        return Int(digits).map { min(100, $0) }
    }
}

private actor Tail {
    private var lines: [String] = []
    func add(_ line: String) {
        lines.append(line)
        if lines.count > 6 { lines.removeFirst() }
    }
    var text: String { lines.joined(separator: " ") }
}
