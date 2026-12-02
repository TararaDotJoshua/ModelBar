import Foundation

enum Paths {
    static let fm = FileManager.default
    static let home = fm.homeDirectoryForCurrentUser
    static let support = home.appendingPathComponent("Library/Application Support/ModelBar")
    static let venvBin = support.appendingPathComponent("venv/bin")
    static let python = venvBin.appendingPathComponent("python")
    static let server = venvBin.appendingPathComponent("mlx_lm.server")
    static let settings = support.appendingPathComponent("settings.json")
    static let logs = home.appendingPathComponent("Library/Logs/ModelBar")
    static let serverLog = logs.appendingPathComponent("server.log")
    static let downloadLog = logs.appendingPathComponent("download.log")
    static let hfHub: URL = {
        if let h = ProcessInfo.processInfo.environment["HF_HOME"] {
            return URL(fileURLWithPath: h).appendingPathComponent("hub")
        }
        return home.appendingPathComponent(".cache/huggingface/hub")
    }()
    static let opencodeDir = home.appendingPathComponent(".config/opencode")
}

struct ModelEntry: Codable, Identifiable, Hashable {
    var repo: String
    var label: String
    var note: String

    var id: String { repo }
    /// Model key used inside OpenCode: `mlx/<slug>`
    var slug: String { (repo.split(separator: "/").last.map(String.init) ?? repo).lowercased() }
    var cacheDir: URL {
        Paths.hfHub.appendingPathComponent("models--" + repo.replacingOccurrences(of: "/", with: "--"))
    }

    static let presets: [ModelEntry] = [
        ModelEntry(repo: "mlx-community/Qwen3.6-35B-A3B-4bit", label: "Qwen3.6 35B-A3B",
                   note: "Best pick · fast MoE"),
        ModelEntry(repo: "mlx-community/Qwen3.6-27B-4bit", label: "Qwen3.6 27B",
                   note: "Smarter, slower (dense)"),
        ModelEntry(repo: "mlx-community/Qwen3.5-9B-4bit", label: "Qwen3.5 9B",
                   note: "Light · leaves RAM free"),
    ]
}

struct Settings: Codable {
    var models: [ModelEntry] = ModelEntry.presets
    var port: Int = 8080
    var temp: Double = 0.6
    var topP: Double = 0.95
    var topK: Int = 20
    var maxTokens: Int = 16384
    var thinking: Bool = true
    var kvBits: Int = 0               // 0 = off, 8 or 4
    var lastModel: String? = nil
    var opencodeDefault: Bool = true  // make the running model OpenCode's default
    var savedOpenCodeModel: String? = nil  // what OpenCode's default was before we took over
    var hasSavedOpenCodeModel: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        models = try c.decodeIfPresent([ModelEntry].self, forKey: .models) ?? d.models
        port = try c.decodeIfPresent(Int.self, forKey: .port) ?? d.port
        temp = try c.decodeIfPresent(Double.self, forKey: .temp) ?? d.temp
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? d.topP
        topK = try c.decodeIfPresent(Int.self, forKey: .topK) ?? d.topK
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? d.maxTokens
        thinking = try c.decodeIfPresent(Bool.self, forKey: .thinking) ?? d.thinking
        kvBits = try c.decodeIfPresent(Int.self, forKey: .kvBits) ?? d.kvBits
        lastModel = try c.decodeIfPresent(String.self, forKey: .lastModel)
        opencodeDefault = try c.decodeIfPresent(Bool.self, forKey: .opencodeDefault) ?? d.opencodeDefault
        savedOpenCodeModel = try c.decodeIfPresent(String.self, forKey: .savedOpenCodeModel)
        hasSavedOpenCodeModel = try c.decodeIfPresent(Bool.self, forKey: .hasSavedOpenCodeModel) ?? false
    }
}

enum ServerState: Equatable {
    case stopped
    case starting(String)
    case running(String)
    case stopping
    case failed(String)
}

struct DownloadInfo {
    var bytes: Int64 = 0
}

func formatGB(_ b: Int64) -> String {
    String(format: b >= 10_000_000_000 ? "%.0f GB" : "%.1f GB", Double(b) / 1e9)
}

/// Size of the file a path points at, following every symlink. nil if missing/dangling.
func followedSize(_ path: String) -> Int64? {
    var st = stat()
    guard stat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
    return Int64(st.st_size)
}

/// All entries (files and symlinks) under a directory, recursively, without descending into symlinked dirs.
func entries(_ dir: URL) -> [URL] {
    guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { return [] }
    return e.compactMap { $0 as? URL }
}

/// Sum of a directory's files with symlinks followed. huggingface_hub 2.x keeps big
/// (Xet) files in a shared hub/blobs/xx/ store and symlinks to them, so plain
/// directory sizes miss nearly all of a model.
func followedDirectorySize(_ dir: URL) -> Int64 {
    entries(dir).reduce(0) { $0 + (followedSize($1.path) ?? 0) }
}

/// Bytes of in-progress (.incomplete) files under a directory.
func incompleteBytes(_ dir: URL) -> Int64 {
    entries(dir).filter { $0.lastPathComponent.hasSuffix(".incomplete") }
        .reduce(0) { $0 + (followedSize($1.path) ?? 0) }
}

/// Real file locations behind a model's blob symlinks that live in the shared store.
func sharedBlobTargets(ofCacheDir cacheDir: URL) -> Set<String> {
    let shared = Paths.hfHub.appendingPathComponent("blobs").resolvingSymlinksInPath().path + "/"
    var out = Set<String>()
    for u in entries(cacheDir.appendingPathComponent("blobs")) {
        let r = u.resolvingSymlinksInPath().path
        if r != u.path, r.hasPrefix(shared) { out.insert(r) }
    }
    return out
}
