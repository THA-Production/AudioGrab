import Darwin
import Foundation

/// The optional stem-separation engine: Demucs (Meta's open-source model) running in its own
/// private Python environment inside Application Support. Nothing is installed system-wide.
///
///   uv (single binary)  ->  Python 3.11  ->  torch + demucs  ->  the htdemucs model
@MainActor
final class StemEngine: ObservableObject {
    static let shared = StemEngine()

    enum Status: Equatable {
        case unsupported
        case notInstalled
        case installing(step: String, detail: String)
        case ready
        case failed(String)
    }

    @Published private(set) var status: Status = .notInstalled
    private var installTask: Task<Void, Never>?

    // MARK: Locations

    nonisolated static var rootDirectory: URL {
        // For testing the installer without touching the real install.
        if let override = ProcessInfo.processInfo.environment["AUDIOGRAB_STEMS_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return support.appendingPathComponent("AudioGrab/stems", isDirectory: true)
    }

    nonisolated private static var uv: URL { rootDirectory.appendingPathComponent("bin/uv") }
    nonisolated private static var venv: URL { rootDirectory.appendingPathComponent("venv", isDirectory: true) }
    nonisolated private static var pythonStore: URL { rootDirectory.appendingPathComponent("python", isDirectory: true) }
    nonisolated private static var cache: URL { rootDirectory.appendingPathComponent("cache", isDirectory: true) }
    nonisolated private static var modelHome: URL { rootDirectory.appendingPathComponent("models", isDirectory: true) }
    nonisolated private static var marker: URL { rootDirectory.appendingPathComponent("installed-v1") }
    nonisolated static var python: URL { venv.appendingPathComponent("bin/python") }

    /// Torch stopped publishing Intel Mac builds, so stems need Apple Silicon.
    nonisolated static var isSupportedMac: Bool {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
    }

    var isReady: Bool { status == .ready }

    var isInstalling: Bool {
        if case .installing = status { return true }
        return false
    }

    var diskUsage: String? {
        guard FileManager.default.fileExists(atPath: Self.rootDirectory.path) else { return nil }
        var total: Int64 = 0
        if let walker = FileManager.default.enumerator(
            at: Self.rootDirectory, includingPropertiesForKeys: [.totalFileAllocatedSizeKey]) {
            for case let url as URL in walker {
                total += Int64((try? url.resourceValues(forKeys: [.totalFileAllocatedSizeKey]).totalFileAllocatedSize) ?? 0)
            }
        }
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter.string(fromByteCount: total)
    }

    private init() { refresh() }

    func refresh() {
        guard !isInstalling else { return }
        if !Self.isSupportedMac {
            status = .unsupported
        } else if FileManager.default.fileExists(atPath: Self.marker.path),
                  FileManager.default.isExecutableFile(atPath: Self.python.path) {
            status = .ready
        } else if case .failed = status {
            // keep showing the last error until the user tries again
        } else {
            status = .notInstalled
        }
    }

    // MARK: Environment for running Demucs

    nonisolated static func environment(ffmpegDirectory: URL?) -> [String: String] {
        var env = ToolLocator.environment()
        env["TORCH_HOME"] = modelHome.path
        env["PYTHONNOUSERSITE"] = "1"
        env["OMP_NUM_THREADS"] = env["OMP_NUM_THREADS"] ?? "\(max(2, ProcessInfo.processInfo.activeProcessorCount))"
        if let ffmpegDirectory {
            env["PATH"] = ffmpegDirectory.path + ":" + (env["PATH"] ?? "")
        }
        return env
    }

    // MARK: Install

    func install() {
        guard installTask == nil, status != .ready, Self.isSupportedMac else { return }
        installTask = Task {
            do {
                try await runInstall()
                status = .ready
            } catch is CancellationError {
                status = .notInstalled
            } catch {
                status = .failed(error.localizedDescription)
            }
            installTask = nil
        }
    }

    func cancelInstall() {
        installTask?.cancel()
    }

    /// Installs and waits, for callers that need the engine right now.
    func installAndWait() async {
        install()
        await installTask?.value
    }

    private func set(_ step: String, _ detail: String = "") {
        status = .installing(step: step, detail: detail)
    }

    private func runInstall() async throws {
        let fileManager = FileManager.default
        let root = Self.rootDirectory
        try fileManager.createDirectory(at: root.appendingPathComponent("bin"), withIntermediateDirectories: true)
        try? fileManager.removeItem(at: Self.marker)

        // 1. uv: a single small program that fetches Python and the packages.
        set("Step 1 of 4: downloading the installer…")
        if !fileManager.isExecutableFile(atPath: Self.uv.path) {
            let source = URL(string: "https://github.com/astral-sh/uv/releases/latest/download/uv-aarch64-apple-darwin.tar.gz")!
            let (archive, response) = try await URLSession.shared.download(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw ToolError.message("GitHub answered with an unexpected response while downloading the installer.")
            }
            let scratch = root.appendingPathComponent("tmp", isDirectory: true)
            try? fileManager.removeItem(at: scratch)
            try fileManager.createDirectory(at: scratch, withIntermediateDirectories: true)
            defer { try? fileManager.removeItem(at: scratch) }
            let tarball = scratch.appendingPathComponent("uv.tar.gz")
            try fileManager.moveItem(at: archive, to: tarball)
            let untar = try await ProcessRunner.capture(
                executable: URL(fileURLWithPath: "/usr/bin/tar"),
                arguments: ["-xzf", tarball.path, "-C", scratch.path], environment: [:])
            guard untar.status == 0 else { throw ToolError.message("Couldn't unpack the installer: \(untar.output)") }
            let extracted = scratch.appendingPathComponent("uv-aarch64-apple-darwin/uv")
            guard fileManager.fileExists(atPath: extracted.path) else {
                throw ToolError.message("The installer download didn't contain uv.")
            }
            try? fileManager.removeItem(at: Self.uv)
            try fileManager.moveItem(at: extracted, to: Self.uv)
            try fileManager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: Self.uv.path)
            _ = removexattr(Self.uv.path, "com.apple.quarantine", 0)
        }
        try Task.checkCancellation()

        var env = Self.environment(ffmpegDirectory: nil)
        env["UV_CACHE_DIR"] = Self.cache.path
        env["UV_PYTHON_INSTALL_DIR"] = Self.pythonStore.path
        env["UV_NO_PROGRESS"] = "1"

        // 2. A private Python.
        set("Step 2 of 4: setting up Python…")
        try? fileManager.removeItem(at: Self.venv)
        try await run(Self.uv, ["venv", "--python", "3.11", Self.venv.path], env, step: "Step 2 of 4: setting up Python…")

        // 3. Demucs and the libraries it needs (about 450 MB).
        set("Step 3 of 4: downloading Demucs (about 450 MB)…")
        try await run(
            Self.uv,
            ["pip", "install", "--python", Self.python.path,
             "torch==2.5.1", "torchaudio==2.5.1", "demucs==4.0.1", "numpy<2", "soundfile"],
            env, step: "Step 3 of 4: downloading Demucs (about 450 MB)…")

        // 4. The model itself (about 80 MB), fetched once so the first split isn't slow.
        set("Step 4 of 4: downloading the separation model…")
        try fileManager.createDirectory(at: Self.modelHome, withIntermediateDirectories: true)
        try await run(
            Self.python,
            ["-c", "from demucs.pretrained import get_model; get_model('htdemucs'); print('model ready')"],
            env, step: "Step 4 of 4: downloading the separation model…")

        fileManager.createFile(atPath: Self.marker.path, contents: Data("demucs 4.0.1 htdemucs\n".utf8))
        try? fileManager.removeItem(at: Self.cache) // pip's download cache; no longer needed
    }

    private func run(_ executable: URL, _ arguments: [String], _ env: [String: String], step: String) async throws {
        let tail = TailBuffer()
        let status = try await ProcessRunner.run(executable: executable, arguments: arguments, environment: env) { line, _ in
            await tail.add(line)
            let shown = String(line.trimmingCharacters(in: .whitespaces).prefix(80))
            if !shown.isEmpty { await MainActor.run { StemEngine.shared.set(step, shown) } }
        }
        guard status == 0 else {
            throw ToolError.message("\(executable.lastPathComponent) failed (code \(status)). " + (await tail.text))
        }
    }

    // MARK: Remove

    func remove() {
        guard !isInstalling else { return }
        try? FileManager.default.removeItem(at: Self.rootDirectory)
        status = Self.isSupportedMac ? .notInstalled : .unsupported
    }
}

private actor TailBuffer {
    private var lines: [String] = []
    func add(_ line: String) {
        lines.append(line)
        if lines.count > 6 { lines.removeFirst() }
    }
    var text: String { lines.joined(separator: " ") }
}
