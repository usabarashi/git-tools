# Setup

This tool has two distinct environments:

- **Build environment** — the machine that compiles the binary. Needs full Xcode.
- **Runtime environment** — the machine that runs `git commit-message`. Needs only
  macOS with Apple Intelligence enabled; no Xcode, no Command Line Tools.

They can be the same machine. The sections below are independent — set up only
what each machine needs.

---

## Build environment

The machine where you run `swift build`.

### Requirements

| Component | Version / detail | Why |
| --- | --- | --- |
| macOS | 26 (Tahoe) or later | `FoundationModels` SDK target is `macosx26.0` |
| Chip | Apple silicon | Apple Intelligence is Apple-silicon only |
| **Xcode** | **26.4 or later**, full Xcode (not just Command Line Tools) | Full Xcode supplies the `FoundationModelsMacros` plugin that expands `@Generable`; the **26.4 SDK** is required on top of that because the build calls `SystemLanguageModel.contextSize` / `tokenCount(for:)`, which the 26.0–26.3 SDKs do not declare — an older Xcode fails to compile even though the call sits behind `#available` |
| Swift | 6.0+ toolchain (bundled with Xcode) | Builds the package |

> **Why Command Line Tools are not enough.** The on-device model, sessions, and
> `respond(...)` all work under Command Line Tools. But the `@Generable` /
> `@Guide` macros require the `FoundationModelsMacros` plugin, which is absent
> from `/Library/Developer/CommandLineTools`. Without it the build fails with
> `external macro implementation type 'FoundationModelsMacros.GenerableMacro'
> could not be found`. The plugin is bundled inside `Xcode.app`.

### 1. Install Xcode

Install **Xcode** from the App Store, or download it from
<https://developer.apple.com/download/applications/>.

### 2. Point the toolchain at Xcode

Command Line Tools may be the active developer directory. Switch it to Xcode:

```sh
sudo xcode-select -s /Applications/Xcode.app
```

Verify:

```sh
xcode-select -p
# -> /Applications/Xcode.app/Contents/Developer

xcodebuild -version
# -> Xcode 26.4 or newer (the 26.4 SDK declares contextSize / tokenCount)

swift --version
# -> Apple Swift version 6.x ... Target: arm64-apple-macosx26.0
```

If `xcode-select -p` still prints `/Library/Developer/CommandLineTools`, the
switch did not take effect — re-run step 2.

### 3. Build

```sh
swift build -c release
```

The products are five small native binaries at `.build/release/git-commit-message`,
`.build/release/git-branch-name`, `.build/release/git-branch-clean`,
`.build/release/git-worktree-clean`, and `.build/release/git-secret-check`. The
model is not bundled — it is the system on-device model, linked dynamically. The
macro is fully expanded at compile time, so the binaries have no build-time
dependency baked in: they run on any compliant runtime machine without Xcode.
`git-branch-clean` and `git-worktree-clean` link no model at all and run anywhere
git does.

`git-worktree-clean` is the only destructive subcommand, so it ships with an
end-to-end regression suite that works in throwaway repositories under `$TMPDIR`
(it never touches the repository you run it from):

```sh
swift build -c release
scripts/test-worktree-clean.sh
```

### 4. Install on PATH

git discovers any `git-<name>` executable on `PATH` as a subcommand, so the
binaries are callable as `git commit-message`, `git branch-name`,
`git branch-clean`, `git worktree-clean`, and `git secret-check`.

```sh
mkdir -p ~/.local/bin
ln -sf "$(pwd)/.build/release/git-commit-message" ~/.local/bin/git-commit-message
ln -sf "$(pwd)/.build/release/git-branch-name" ~/.local/bin/git-branch-name
ln -sf "$(pwd)/.build/release/git-branch-clean" ~/.local/bin/git-branch-clean
ln -sf "$(pwd)/.build/release/git-worktree-clean" ~/.local/bin/git-worktree-clean
ln -sf "$(pwd)/.build/release/git-secret-check" ~/.local/bin/git-secret-check

# Ensure ~/.local/bin is on PATH (add to ~/.zshrc if missing)
case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc ;; esac
```

Symlinks mean a later `swift build -c release` updates the installed commands in
place — no reinstall needed.

---

## Runtime environment

The machine where you run `git commit-message`. Needs **neither Xcode nor
Command Line Tools** — only the OS and an enabled model.

### Requirements

| Component | Version / detail |
| --- | --- |
| macOS | 26 (Tahoe) or later on Apple silicon |
| Apple Intelligence | Enabled, with the on-device model downloaded |
| git | Any recent version |
| The binary | Built per the build section, on `PATH` as `git-commit-message` |

### Enable Apple Intelligence

1. Open **System Settings** > **Apple Intelligence & Siri**.
2. Turn on **Apple Intelligence**. Sign in with your Apple Account if prompted.
3. Wait for the on-device model to finish downloading (several GB; progress is
   shown in the same pane).

### Verify

```sh
git add -A
git commit-message --dry-run   # prints the model prompt; works even before enabling AI
git commit-message             # prints a commit message once AI is enabled
```

`--dry-run` never calls the model, so use it to confirm the binary and git
plumbing work before Apple Intelligence finishes setting up.

### Troubleshooting

The tool checks model availability before generating and exits non-zero with a
reason on stderr:

| Message | Cause | Fix |
| --- | --- | --- |
| `Apple Intelligence is not enabled...` | `appleIntelligenceNotEnabled` | Enable it in System Settings (above) |
| `the on-device model is not ready yet...` | `modelNotReady` | The model is still downloading; wait and retry |
| `this device does not support Apple Intelligence` | `deviceNotEligible` | Unsupported hardware/region; cannot run here |
| `no staged changes...` | Nothing staged | `git add` your changes first |

Errors are written to stderr and stdout is left empty, so a failed run does not
pollute a `git commit-message | git commit -F -` pipeline.
