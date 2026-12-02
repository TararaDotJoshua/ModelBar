import Foundation
import AppKit
import Darwin
import ServiceManagement

@MainActor
final class Controller: ObservableObject {
    @Published var settings: Settings { didSet { saveSettings() } }
    @Published var state: ServerState = .stopped
    @Published var downloaded: Set<String> = []
    @Published var downloads: [String: DownloadInfo] = [:]
    @Published var sizes: [String: Int64] = [:]
    @Published var memoryBytes: Int64 = 0
    @Published var newRepo = ""
    @Published var message: String?
    @Published var launchAtLogin = SMAppService.mainApp.status == .enabled

    private let fm = FileManager.default
    private var server: Process?
    private var userStopping = false
    private var downloadProcs: [String: Process] = [:]
    private var timer: Timer?

    var runtimeOK: Bool { fm.isExecutableFile(atPath: Paths.server.path) }

    init() {
        try? FileManager.default.createDirectory(at: Paths.support, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: Paths.logs, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: Paths.settings),
           let s = try? JSONDecoder().decode(Settings.self, from: data) {
            settings = s
        } else {
            settings = Settings()
        }
        killOrphans()
        restoreOpenCodeDefault()   // in case we crashed while a model was the default
        refreshDownloaded()
        fetchMissingSizes()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification,
                                               object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shutdownSync() }
        }
    }

    // MARK: - Derived state

    var activeRepo: String? {
        switch state {
        case .starting(let r), .running(let r): return r
        default: return nil
        }
    }
    var isServerActive: Bool { server != nil }
    func model(_ repo: String) -> ModelEntry? { settings.models.first { $0.repo == repo } }

    var menuIcon: String {
        switch state {
        case .running: return "cpu.fill"
        case .starting, .stopping: return "hourglass"
        case .failed: return "exclamationmark.triangle"
        case .stopped: return downloads.isEmpty ? "cpu" : "arrow.down.circle"
        }
    }

    var stateTitle: String {
        switch state {
        case .stopped: return "No model running"
        case .starting(let r): return "Loading \(model(r)?.label ?? r)…"
        case .running(let r): return model(r)?.label ?? r
        case .stopping: return "Stopping…"
        case .failed: return "Model stopped unexpectedly"
        }
    }

    var stateDetail: String {
        switch state {
        case .stopped: return "Pick a model below to start it on port \(settings.port)."
        case .starting: return "Reading weights into memory" + (memoryBytes > 0 ? " · \(formatGB(memoryBytes))" : "")
        case .running: return "Ready on 127.0.0.1:\(settings.port)" + (memoryBytes > 0 ? " · \(formatGB(memoryBytes)) in use" : "")
        case .stopping: return "Freeing memory"
        case .failed(let msg): return msg
        }
    }

    func subtitle(for m: ModelEntry) -> String {
        if let d = downloads[m.repo] {
            let total = sizes[m.repo].map { " / " + formatGB($0) } ?? ""
            return "Downloading \(formatGB(d.bytes))\(total)"
        }
        var parts = [m.note]
        if let s = sizes[m.repo] { parts.append(formatGB(s)) }
        if !downloaded.contains(m.repo) { parts.append("not downloaded") }
        return parts.joined(separator: " · ")
    }

    func progress(_ m: ModelEntry) -> Double {
        guard let d = downloads[m.repo], let total = sizes[m.repo], total > 0 else { return 0 }
        return min(1, Double(d.bytes) / Double(total))
    }

    // MARK: - Periodic refresh

    private func tick() {
        // In-progress files may sit in the shared store; only attributable when one download runs.
        let sharedPartial = downloads.count == 1 ? incompleteBytes(Paths.hfHub.appendingPathComponent("blobs")) : 0
        for repo in downloads.keys {
            if let m = model(repo) {
                downloads[repo]?.bytes = followedDirectorySize(m.cacheDir.appendingPathComponent("blobs")) + sharedPartial
            }
        }
        refreshDownloaded()
        if let p = server, p.isRunning { memoryBytes = footprint(p.processIdentifier) } else { memoryBytes = 0 }
    }

    func refreshDownloaded() {
        var set = Set<String>()
        for m in settings.models where downloads[m.repo] == nil && isComplete(m) { set.insert(m.repo) }
        if set != downloaded {
            downloaded = set
            syncOpenCode(activeRepo: activeRepo)
        }
    }

    private func isComplete(_ m: ModelEntry) -> Bool {
        let snaps = m.cacheDir.appendingPathComponent("snapshots")
        guard let dirs = try? fm.contentsOfDirectory(at: snaps, includingPropertiesForKeys: nil),
              dirs.contains(where: { fm.fileExists(atPath: $0.appendingPathComponent("config.json").path) })
        else { return false }
        let blobsDir = m.cacheDir.appendingPathComponent("blobs")
        if entries(blobsDir).contains(where: { $0.lastPathComponent.hasSuffix(".incomplete") }) { return false }
        // Every file in the snapshot must resolve to a real file (no dangling links).
        for d in dirs where fm.fileExists(atPath: d.appendingPathComponent("config.json").path) {
            if entries(d).contains(where: { followedSize($0.path) == nil && !isDir($0) }) { return false }
        }
        if let total = sizes[m.repo], total > 0 {
            return Double(followedDirectorySize(blobsDir)) >= Double(total) * 0.98
        }
        return true
    }

    private func isDir(_ u: URL) -> Bool {
        var d: ObjCBool = false
        return fm.fileExists(atPath: u.path, isDirectory: &d) && d.boolValue
    }

    private func footprint(_ pid: Int32) -> Int64 {
        var info = rusage_info_v4()
        let r = withUnsafeMutablePointer(to: &info) { p in
            p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        return r == 0 ? Int64(info.ri_phys_footprint) : 0
    }

    func fetchMissingSizes() {
        for m in settings.models where sizes[m.repo] == nil {
            let repo = m.repo
            guard let url = URL(string: "https://huggingface.co/api/models/\(repo)?blobs=true") else { continue }
            Task {
                guard let (data, resp) = try? await URLSession.shared.data(from: url),
                      (resp as? HTTPURLResponse)?.statusCode == 200,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let sibs = obj["siblings"] as? [[String: Any]] else { return }
                let total = sibs.reduce(Int64(0)) { $0 + ((($1["size"] as? NSNumber)?.int64Value) ?? 0) }
                if total > 0 { self.sizes[repo] = total; self.refreshDownloaded() }
            }
        }
    }

    // MARK: - Model list

    func addModel() {
        let repo = newRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "https://huggingface.co/", with: "")
        guard repo.split(separator: "/").count == 2 else {
            message = "Use a Hugging Face repo id like mlx-community/Qwen3.6-35B-A3B-6bit"
            return
        }
        guard model(repo) == nil else { message = "Already in the list."; return }
        let name = String(repo.split(separator: "/").last!)
        settings.models.append(ModelEntry(repo: repo, label: name, note: "Custom"))
        newRepo = ""
        message = nil
        fetchMissingSizes()
        refreshDownloaded()
    }

    func removeModel(_ m: ModelEntry) {
        guard activeRepo != m.repo else { return }
        settings.models.removeAll { $0.repo == m.repo }
        syncOpenCode(activeRepo: activeRepo)
    }

    func deleteDownload(_ m: ModelEntry) {
        guard activeRepo != m.repo else { message = "Stop the model before deleting it."; return }
        let alert = NSAlert()
        alert.messageText = "Delete \(m.label) from disk?"
        alert.informativeText = "This frees \(sizes[m.repo].map(formatGB) ?? "its space"). You can download it again later."
        alert.addButton(withTitle: "Delete")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        // Big files live in the shared store; delete the ones no other model links to.
        var keep = Set<String>()
        if let others = try? fm.contentsOfDirectory(at: Paths.hfHub, includingPropertiesForKeys: nil) {
            for dir in others where dir.lastPathComponent.hasPrefix("models--") && dir != m.cacheDir {
                keep.formUnion(sharedBlobTargets(ofCacheDir: dir))
            }
        }
        for target in sharedBlobTargets(ofCacheDir: m.cacheDir).subtracting(keep) { try? fm.removeItem(atPath: target) }
        try? fm.removeItem(at: m.cacheDir)
        refreshDownloaded()
        syncOpenCode(activeRepo: activeRepo)
    }

    func revealInFinder(_ m: ModelEntry) {
        NSWorkspace.shared.activateFileViewerSelecting([m.cacheDir])
    }

    // MARK: - Downloads

    func download(_ m: ModelEntry) {
        guard runtimeOK, downloadProcs[m.repo] == nil else { return }
        let p = Process()
        p.executableURL = Paths.python
        p.arguments = ["-c", "import sys; from huggingface_hub import snapshot_download; snapshot_download(repo_id=sys.argv[1])", m.repo]
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        p.environment = env
        if let h = logHandle(Paths.downloadLog, truncate: false) { p.standardOutput = h; p.standardError = h }
        let repo = m.repo
        p.terminationHandler = { proc in
            let ok = proc.terminationStatus == 0
            let reason = proc.terminationReason
            Task { @MainActor in
                self.downloadProcs[repo] = nil
                self.downloads[repo] = nil
                self.refreshDownloaded()
                if ok {
                    self.message = nil
                    self.syncOpenCode(activeRepo: self.activeRepo)
                } else if reason != .uncaughtSignal {
                    self.message = "Download of \(repo) failed. Check Logs."
                }
            }
        }
        do {
            try p.run()
            downloadProcs[repo] = p
            downloads[repo] = DownloadInfo()
            message = nil
        } catch {
            message = "Couldn't start download: \(error.localizedDescription)"
        }
    }

    func cancelDownload(_ m: ModelEntry) {
        downloadProcs[m.repo]?.terminate()
    }

    // MARK: - Server

    func run(_ m: ModelEntry) {
        Task {
            if server != nil { await stopServer(restore: false) }
            launch(m)
        }
    }

    func restart() {
        guard let r = activeRepo, let m = model(r) else { return }
        run(m)
    }

    private func launch(_ m: ModelEntry) {
        guard runtimeOK else { state = .failed("MLX runtime missing. Run setup.sh from the ModelBar repo."); return }
        var args = ["--model", m.repo, "--host", "127.0.0.1", "--port", "\(settings.port)",
                    "--temp", String(format: "%.2f", settings.temp),
                    "--top-p", String(format: "%.2f", settings.topP),
                    "--top-k", "\(settings.topK)",
                    "--max-tokens", "\(settings.maxTokens)"]
        if !settings.thinking { args += ["--chat-template-args", "{\"enable_thinking\":false}"] }
        if settings.kvBits > 0 { args += ["--kv-bits", "\(settings.kvBits)"] }

        let p = Process()
        p.executableURL = Paths.server
        p.arguments = args
        var env = ProcessInfo.processInfo.environment
        env["HF_HUB_OFFLINE"] = "1"
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        p.environment = env
        if let h = logHandle(Paths.serverLog, truncate: true) { p.standardOutput = h; p.standardError = h }
        p.terminationHandler = { proc in
            Task { @MainActor in self.serverExited(proc) }
        }
        do {
            try p.run()
        } catch {
            state = .failed("Couldn't start: \(error.localizedDescription)")
            return
        }
        server = p
        userStopping = false
        state = .starting(m.repo)
        message = nil
        settings.lastModel = m.repo
        Task { await waitUntilReady(p, repo: m.repo) }
    }

    private func waitUntilReady(_ p: Process, repo: String) async {
        let url = URL(string: "http://127.0.0.1:\(settings.port)/v1/models")!
        var req = URLRequest(url: url)
        req.timeoutInterval = 2
        for _ in 0..<900 {
            guard server === p, p.isRunning else { return }
            if let (_, resp) = try? await URLSession.shared.data(for: req),
               (resp as? HTTPURLResponse)?.statusCode == 200 {
                state = .running(repo)
                syncOpenCode(activeRepo: repo)
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
    }

    private func serverExited(_ proc: Process) {
        guard proc === server else { return }
        server = nil
        memoryBytes = 0
        if userStopping {
            state = .stopped
        } else {
            state = .failed(lastLogLine() ?? "Exited with code \(proc.terminationStatus). Check Logs.")
        }
        userStopping = false
        restoreOpenCodeDefault()
    }

    func stopServer(restore: Bool = true) async {
        guard let p = server else { return }
        userStopping = true
        state = .stopping
        p.terminate()
        for _ in 0..<50 where p.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        for _ in 0..<20 where p.isRunning { try? await Task.sleep(nanoseconds: 100_000_000) }
        if server === p {   // termination handler hasn't run yet
            server = nil
            memoryBytes = 0
            state = .stopped
            userStopping = false
        }
        if restore { restoreOpenCodeDefault() }
    }

    private func shutdownSync() {
        for p in downloadProcs.values { p.terminate() }
        if let p = server {
            userStopping = true
            p.terminate()
            let deadline = Date().addingTimeInterval(5)
            while p.isRunning && Date() < deadline { usleep(100_000) }
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        restoreOpenCodeDefault()
    }

    private func killOrphans() {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
        p.arguments = ["-f", "ModelBar/venv/bin/mlx_lm.server"]
        try? p.run()
        p.waitUntilExit()
    }

    private func logHandle(_ url: URL, truncate: Bool) -> FileHandle? {
        if truncate || !fm.fileExists(atPath: url.path) { fm.createFile(atPath: url.path, contents: nil) }
        guard let h = try? FileHandle(forWritingTo: url) else { return nil }
        h.seekToEndOfFile()
        return h
    }

    private func lastLogLine() -> String? {
        guard let s = try? String(contentsOf: Paths.serverLog, encoding: .utf8) else { return nil }
        let lines = s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let pick = lines.last { $0.contains("Error") || $0.contains("error") } ?? lines.last
        return pick.map { String($0.prefix(220)) }
    }

    func openLogs() {
        if !fm.fileExists(atPath: Paths.serverLog.path) { fm.createFile(atPath: Paths.serverLog.path, contents: nil) }
        NSWorkspace.shared.open(Paths.serverLog)
    }

    // MARK: - OpenCode

    var openCodeConfigURL: URL {
        let json = Paths.opencodeDir.appendingPathComponent("opencode.json")
        let jsonc = Paths.opencodeDir.appendingPathComponent("opencode.jsonc")
        if fm.fileExists(atPath: json.path) { return json }
        if fm.fileExists(atPath: jsonc.path) { return jsonc }
        return json
    }

    private func readOpenCodeConfig() -> [String: Any]? {
        let url = openCodeConfigURL
        guard fm.fileExists(atPath: url.path) else { return [:] }
        guard let data = try? Data(contentsOf: url) else { return nil }
        if data.isEmpty { return [:] }
        return (try? JSONSerialization.jsonObject(with: data, options: [.json5Allowed])) as? [String: Any]
    }

    private func writeOpenCodeConfig(_ obj: [String: Any]) {
        let url = openCodeConfigURL
        try? fm.createDirectory(at: Paths.opencodeDir, withIntermediateDirectories: true)
        let backup = url.appendingPathExtension("modelbar-backup")
        if fm.fileExists(atPath: url.path) && !fm.fileExists(atPath: backup.path) {
            try? fm.copyItem(at: url, to: backup)
        }
        guard let data = try? JSONSerialization.data(withJSONObject: obj,
                                                      options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
        else { return }
        try? data.write(to: url, options: .atomic)
    }

    /// Registers every downloaded model as `mlx/<slug>` in OpenCode, and (optionally)
    /// makes the running model OpenCode's default.
    func syncOpenCode(activeRepo: String?) {
        guard var cfg = readOpenCodeConfig() else {
            message = "Couldn't parse \(openCodeConfigURL.lastPathComponent); left it untouched."
            return
        }
        if cfg["$schema"] == nil { cfg["$schema"] = "https://opencode.ai/config.json" }
        var providers = cfg["providers"] as? [String: Any] ?? [:]
        var models: [String: Any] = [:]
        for m in settings.models where downloaded.contains(m.repo) || m.repo == activeRepo {
            models[m.slug] = ["name": "\(m.label) (local)", "modelID": m.repo]
        }
        providers["mlx"] = [
            "name": "MLX (local)",
            "package": "@opencode/ai/providers/openai-compatible",
            "settings": ["baseURL": "http://127.0.0.1:\(settings.port)/v1", "apiKey": "local"],
            "models": models,
        ] as [String: Any]
        cfg["providers"] = providers

        if let r = activeRepo, settings.opencodeDefault, let m = model(r) {
            let current = cfg["model"] as? String
            if !(current?.hasPrefix("mlx/") ?? false) {
                settings.savedOpenCodeModel = current
                settings.hasSavedOpenCodeModel = true
            }
            cfg["model"] = "mlx/\(m.slug)"
        }
        writeOpenCodeConfig(cfg)
    }

    /// Puts OpenCode's default model back to what it was before a local model took over.
    func restoreOpenCodeDefault() {
        guard settings.hasSavedOpenCodeModel, var cfg = readOpenCodeConfig() else { return }
        if let cur = cfg["model"] as? String, cur.hasPrefix("mlx/") {
            if let saved = settings.savedOpenCodeModel { cfg["model"] = saved } else { cfg.removeValue(forKey: "model") }
            writeOpenCodeConfig(cfg)
        }
        settings.hasSavedOpenCodeModel = false
        settings.savedOpenCodeModel = nil
    }

    // MARK: - Misc

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            message = "Login item: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func copy(_ s: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    private func saveSettings() {
        if let data = try? JSONEncoder().encode(settings) { try? data.write(to: Paths.settings, options: .atomic) }
    }
}
