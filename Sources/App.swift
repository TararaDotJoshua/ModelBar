import SwiftUI
import AppKit

@main
struct ModelBarApp: App {
    @StateObject private var ctl = Controller()

    var body: some Scene {
        MenuBarExtra {
            MenuView().environmentObject(ctl)
        } label: {
            Image(systemName: ctl.menuIcon)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuView: View {
    @EnvironmentObject var c: Controller
    @State private var showGen = false
    @State private var showOC = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if !c.runtimeOK {
                Text("MLX runtime not found. Run setup.sh from the ModelBar repo, then reopen ModelBar.")
                    .font(.caption).foregroundStyle(.red)
            }

            Divider()

            Text("MODELS").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            VStack(spacing: 10) {
                ForEach(c.settings.models) { m in ModelRow(m: m) }
            }
            HStack(spacing: 6) {
                TextField("Add a Hugging Face MLX repo, e.g. mlx-community/…", text: $c.newRepo)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    .onSubmit { c.addModel() }
                Button("Add") { c.addModel() }
                    .disabled(c.newRepo.trimmingCharacters(in: .whitespaces).isEmpty)
            }

            Divider()

            DisclosureGroup("Generation", isExpanded: $showGen) { generation.padding(.top, 6) }
            DisclosureGroup("OpenCode", isExpanded: $showOC) { opencode.padding(.top, 6) }

            if let msg = c.message {
                Text(msg).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            HStack {
                Button("Logs") { c.openLogs() }
                Toggle("Open at login", isOn: Binding(get: { c.launchAtLogin }, set: { c.setLaunchAtLogin($0) }))
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 360)
    }

    private var stateColor: Color {
        switch c.state {
        case .running: return .green
        case .starting, .stopping: return .yellow
        case .failed: return .red
        case .stopped: return .secondary
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 10) {
            Circle().fill(stateColor).frame(width: 9, height: 9).padding(.top, 5)
            VStack(alignment: .leading, spacing: 2) {
                Text(c.stateTitle).font(.headline)
                Text(c.stateDetail).font(.caption).foregroundStyle(.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if c.isServerActive {
                Button("Stop") { Task { await c.stopServer() } }
            }
        }
    }

    private var generation: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledSlider(title: "Temperature", value: $c.settings.temp, range: 0...1.5, step: 0.05)
            LabeledSlider(title: "Top-p", value: $c.settings.topP, range: 0.5...1, step: 0.01)
            Picker("Max output", selection: $c.settings.maxTokens) {
                ForEach([4096, 8192, 16384, 32768], id: \.self) { Text("\($0 / 1024)K tokens").tag($0) }
            }
            Picker("KV cache", selection: $c.settings.kvBits) {
                Text("Full precision").tag(0)
                Text("8-bit (saves RAM)").tag(8)
                Text("4-bit (saves more)").tag(4)
            }
            Toggle("Thinking (reasoning before answering)", isOn: $c.settings.thinking)
            HStack {
                Text("Port")
                TextField("", value: $c.settings.port, format: .number.grouping(.never))
                    .textFieldStyle(.roundedBorder).frame(width: 70)
                Spacer()
                if c.isServerActive { Button("Restart to apply") { c.restart() } }
            }
            Text("Changes apply the next time a model starts.").font(.caption2).foregroundStyle(.secondary)
        }
        .font(.callout)
    }

    private var opencode: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle("Make the running model OpenCode's default", isOn: $c.settings.opencodeDefault)
            Text("Your previous default comes back when you stop the model.")
                .font(.caption2).foregroundStyle(.secondary)
            if let r = c.activeRepo, let m = c.model(r) {
                HStack {
                    Text("opencode -m mlx/\(m.slug)").font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button("Copy") { c.copy("opencode -m mlx/\(m.slug)") }.controlSize(.small)
                }
            }
            HStack {
                Text("~/.config/opencode/\(c.openCodeConfigURL.lastPathComponent)")
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                Button("Sync now") { c.syncOpenCode(activeRepo: c.activeRepo) }.controlSize(.small)
            }
        }
        .font(.callout)
    }
}

struct LabeledSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    var body: some View {
        HStack {
            Text(title).frame(width: 90, alignment: .leading)
            Slider(value: $value, in: range, step: step)
            Text(String(format: "%.2f", value)).monospacedDigit().frame(width: 36, alignment: .trailing)
        }
    }
}

struct ModelRow: View {
    @EnvironmentObject var c: Controller
    let m: ModelEntry

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(m.label).font(.system(size: 13, weight: .medium))
                    if c.activeRepo == m.repo {
                        Image(systemName: "bolt.fill").font(.caption2).foregroundStyle(.green)
                    }
                }
                Text(c.subtitle(for: m)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if c.downloads[m.repo] != nil {
                    ProgressView(value: c.progress(m)).controlSize(.small)
                }
            }
            Spacer(minLength: 4)
            action
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy OpenCode model ID") { c.copy("mlx/\(m.slug)") }
            Button("Copy repo ID") { c.copy(m.repo) }
            Button("Show in Finder") { c.revealInFinder(m) }.disabled(!c.downloaded.contains(m.repo))
            Divider()
            Button("Delete download…") { c.deleteDownload(m) }
                .disabled(!c.downloaded.contains(m.repo) || c.activeRepo == m.repo)
            Button("Remove from list") { c.removeModel(m) }.disabled(c.activeRepo == m.repo)
        }
    }

    @ViewBuilder private var action: some View {
        if c.downloads[m.repo] != nil {
            Button("Cancel") { c.cancelDownload(m) }.controlSize(.small)
        } else if c.activeRepo == m.repo {
            Button("Stop") { Task { await c.stopServer() } }.controlSize(.small)
        } else if c.downloaded.contains(m.repo) {
            Button(c.isServerActive ? "Switch" : "Run") { c.run(m) }
                .buttonStyle(.borderedProminent).controlSize(.small)
        } else {
            Button("Download") { c.download(m) }.controlSize(.small).disabled(!c.runtimeOK)
        }
    }
}
