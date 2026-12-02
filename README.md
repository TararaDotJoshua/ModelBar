# ModelBar

A macOS menu bar app that downloads, runs and controls local [MLX](https://github.com/ml-explore/mlx) models, and wires them into the [OpenCode](https://opencode.ai) CLI.

- **One click to run a model.** Pick a model, download it from Hugging Face, start it. ModelBar runs `mlx_lm.server` for you and exposes an OpenAI-compatible API on `http://127.0.0.1:8080/v1`.
- **OpenCode just works.** ModelBar registers an `mlx` provider in `~/.config/opencode/opencode.json` and, while a model is running, makes it OpenCode's default. Your previous default comes back when you stop the model or quit.
- **Sampling controls in the menu.** Temperature, top-p, top-k, max tokens, thinking on/off and KV-cache quantization.
- **Any MLX model.** Three Qwen presets are built in, and you can add any Hugging Face repo.

## Requirements

| | |
|---|---|
| Mac | Apple Silicon (M1 or later). 16 GB RAM minimum, 32 GB recommended for the larger presets |
| macOS | 14 (Sonoma) or later |
| Xcode Command Line Tools | for the Swift compiler. The installer prompts for them if they're missing |
| Python 3.11–3.13 | the installer installs `python@3.12` with [Homebrew](https://brew.sh) if you don't have one |
| OpenCode (optional) | `brew install opencode` |

The Python packages (`mlx-lm`, `huggingface_hub`, `hf-xet`, pinned in [requirements.txt](requirements.txt)) go into a private virtualenv, so nothing touches your system Python.

## Install

```bash
git clone https://github.com/TararaDotJoshua/ModelBar.git
cd ModelBar
./install.sh
```

Or without cloning first:

```bash
curl -fsSL https://raw.githubusercontent.com/TararaDotJoshua/ModelBar/main/install.sh | zsh
```

The installer:

1. checks the Mac, macOS version and Swift compiler
2. creates the virtualenv at `~/Library/Application Support/ModelBar/venv` and installs the MLX runtime
3. compiles the app, ad-hoc signs it, copies it to `/Applications` and launches it

It's safe to run again. Re-running updates the app and leaves your settings and models in place. Add `--upgrade` to also upgrade the Python packages.

## Use

Click the ModelBar icon in the menu bar, download a model, then start it. The first download is several GB.

| Preset | Notes |
|---|---|
| `mlx-community/Qwen3.6-35B-A3B-4bit` | Best pick. Fast MoE, roughly 45–50 tok/s on an M1 Pro |
| `mlx-community/Qwen3.6-27B-4bit` | Smarter, slower (dense) |
| `mlx-community/Qwen3.5-9B-4bit` | Light, leaves RAM free |

With a model running:

```bash
opencode                      # uses the running model by default
opencode -m mlx/<model-slug>  # or name it; the slug is the lowercased repo name
```

Anything else that speaks the OpenAI API can use `http://127.0.0.1:8080/v1` with any API key.

## Where things live

| Path | What |
|---|---|
| `/Applications/ModelBar.app` | the app |
| `~/Library/Application Support/ModelBar/venv` | Python runtime |
| `~/Library/Application Support/ModelBar/settings.json` | settings |
| `~/Library/Logs/ModelBar/{server,download}.log` | logs. Look here first when something fails |
| `~/.cache/huggingface/hub` | downloaded models (shared with other Hugging Face tools) |
| `~/.config/opencode/opencode.json` | OpenCode config. ModelBar merges into it and keeps a one-time `.modelbar-backup` |

## Develop

```bash
./build.sh               # build, install to /Applications, relaunch
./build.sh --build-only  # just produce build/ModelBar.app
./setup.sh --upgrade     # upgrade the Python runtime
```

There's no Xcode project. `build.sh` compiles `Sources/*.swift` with `swiftc` in Swift 5 mode.

| File | Contents |
|---|---|
| `Sources/App.swift` | SwiftUI views |
| `Sources/Controller.swift` | state, server process, downloads, OpenCode sync |
| `Sources/Model.swift` | paths, settings, file-size helpers |

## Uninstall

```bash
./uninstall.sh
```

Removes the app, the Python runtime, settings and logs. Downloaded models and your OpenCode config are left in place, and the script tells you where they are.

## Known limitations

- Downloads are unauthenticated, so Hugging Face may rate-limit them. A failed download currently shows no reason in the UI. Check `download.log`.
- Download progress moves in jumps, because `hf-xet` buffers in memory before writing.
- `mlx_lm.server` loads whichever model a request names. If OpenCode asks for a different `mlx/*` model, the server swaps to it and the menu doesn't notice.
- The app is ad-hoc signed and built locally, so there is no notarized download.

## License

[MIT](LICENSE)
