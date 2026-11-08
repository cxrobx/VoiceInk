# VoiceInk Local Build

Tracking upstream: `https://github.com/Beingpax/VoiceInk.git` — merged upstream main: **5628765** (2026-10-13, VoiceInk 2.21+; 29 commits since d7b528a).

## Local Patches

The fork preserves local-build patches in its history. Upstream updates are merged into `main`; do not rebase or amend published history. `origin` is `cxrobx/VoiceInk`, and `upstream` is `Beingpax/VoiceInk`.

| File | Change |
|------|--------|
| `VoiceInk/App/Updates/UpdaterViewModel.swift` | Under `LOCAL_BUILD`, never initialize/start Sparkle or enable dashboard-triggered update checks; prevents official releases replacing this local build |
| `VoiceInk/App/MenuBar/MenuBarView.swift` + `VoiceInk/Features/Settings/Views/SettingsView.swift` | Automatic-update toggle and "Check for Updates" buttons wrapped in `#if !LOCAL_BUILD` (manual check would also install the official build) |
| `VoiceInk/Features/Modes/Templates/StarterModeFactory.swift` + `VoiceInk/Features/Onboarding/State/OnboardingCoordinator.swift` | Default transcription model is **Parakeet Unified** (`parakeet-unified-0.6b`) instead of upstream's Parakeet V3; onboarding reads the same constant. Affects fresh installs, onboarding and starter modes only — the installed app's choice lives in prefs |
| `VoiceInk/Infrastructure/Providers/Transcription/FluidAudio/Streaming/FluidAudioUnifiedStreamingProvider.swift` + `VoiceInk/App/Lifecycle/ModelPrewarmService.swift` | **Warm Parakeet Unified streaming manager** (2026-10-18). Upstream builds and loads a fresh `StreamingUnifiedAsrManager` on every dictation and releases it after; that is 0.2 s warm but took ~21 s after an overnight sleep, and short phrases sat on "Transcribing" while the batch fallback queued behind the load. `ParakeetUnifiedStreamingManagerCache` keeps one loaded manager, lent to one session at a time and `reset()` between sessions (an overlapping session gets a private manager, the old way); prewarm on launch/wake also loads it and runs 1 s of silence through it (`streaming warm completed` in the log). Cost is small: app footprint 145 MB with it loaded (2026-10-18) — the 564 MB int8 encoder is mmapped clean pages macOS can evict, not dirty memory. On merge: if upstream rewrites the provider, re-apply the checkout/checkin around `connect`/`disconnect` |
| `VoiceInk/Features/Recording/Presentation/MiniRecorderPanel.swift` | **Mini recorder placed above the live Dock strip** (2026-11-08). Upstream sits the panel on `screen.visibleFrame.minY`, which AppKit caches per process and refreshes only when the real Dock announces a change (window-server notify types 1200/1201, which only the Dock can send). Frosty, the Dock replacement on both Macs, reserves its bar with the same `SLSSetDockRectWithOrientation` call but cannot announce it, so a long-running VoiceInk put the recorder under Frosty's bar or used the strip of the other display. `DockStrip.bottom(of:)` reads `SLSGetDockRectWithOrientation` each time the panel shows; it falls back to `visibleFrame.minY` if SkyLight is unavailable or the Dock is on a side. Evidence and the dead ends (broadcasting 1201 from Frosty is dropped by the window server): Frosty's `scripts/reservation-watch.swift`. On merge: keep the `yPosition` line pointing at `DockStrip.bottom(of:)` |

**Model in use: Parakeet V3, not Unified (since 2026-10-19).** ~30% of push-to-talk recordings end mid-word (the key lifts before the last syllable finishes — measured the same before and after 10-13). V3 and Whisper complete the half-heard word ("you us" → "you usually use"); Unified — streaming *and* its own batch mode — writes only what it fully heard, so "the last half-second gets cut off" started the day all modes moved to Unified. Switched every mode + `CurrentTranscriptionModel` back to `parakeet-tdt-0.6b-v3` (prefs before the revert: `~/Archives/voiceink-prefs/pre-v3-revert-20261019.plist`). Tried and rejected for Unified: synthetic silence before `finish()` (makes it guess; broke 3 of 40 clips) and a fixed 600 ms record-after-release tail (works, but adds visible latency; reverted in ff8fbf52). If Unified is ever wanted again, the remaining idea is a stop-on-silence tail (record after release until ~100 ms below speech level, 600 ms cap). The Unified default and warm-manager patches above stay in place; they are inert while V3 is selected.

That is the whole patch set. On 2026-10-13 (macOS 26.7.1, Xcode 27.0) every toolchain workaround was dropped in favour of upstream: the vendored `LocalPackages/LLMkit`, the stripped `ENABLE_NATIVE_SPEECH_ANALYZER`, the `LocalizedStringResourceCompat.swift` shims, the 14.4 deployment target and its `#available` guards, and the `mlx-swift-lm` pin. They are in history (`backup/pre-merge-20261013`) if an older toolchain ever returns.

**No source edit for the license:** upstream ships a built-in `#if LOCAL_BUILD → .licensed` bypass in `LicenseViewModel.swift`, and `make local` defines `LOCAL_BUILD`. Take upstream's file as-is on every merge. Same for `NativeAppleTranscriptionService.swift` (now at `VoiceInk/Infrastructure/Providers/Transcription/AppleSpeech/`) — upstream guards it properly.

## Pulling Upstream Updates

```bash
cd ~/Projects/VoiceInk      # on the Mac mini
git branch backup/pre-merge-$(date +%Y%m%d) HEAD   # recovery point
git fetch upstream --tags
git merge --no-ff upstream/main
```

**Conflict playbook:** take upstream for every file except the eight in the patch table: re-apply the `#if !LOCAL_BUILD` guards if upstream reshaped the updater code, and re-point `defaultTranscriptionModelName` (and any new hardcoded `parakeet-tdt-0.6b-v3` default — `grep -rn "parakeet-tdt-0.6b-v3" VoiceInk`) at Parakeet Unified. Then run `git diff upstream/main HEAD --stat` and confirm **only** those eight files plus `CLAUDE.md` appear.

Verify the merge, stage only intended files, and create the merge commit. Do not amend published commits or force-push.

## Building & Installing

**Build on the Mac mini, in `~/Projects/VoiceInk`** (since 2026-11-08). The laptop's `~/VoiceInk` is retired; the laptop keeps a `~/Projects/VoiceInk` clone that `cx-reconcile` holds on the same commits. Xcode 27.0; a fresh machine first needs `xcodebuild -downloadComponent MetalToolchain` (~840 MB, for mlx-swift's Metal shaders).

Don't use `make local` on the mini; it hangs with no output, in two places:
- **Signing inside xcodebuild** asks SecurityAgent for the Developer ID key. Build unsigned and sign afterwards with `codesign`, which already has access.
- **Package resolution** reads a saved github.com internet password from the keychain (SwiftPM's `KeychainAuthorizationProvider`, seen with `sample`). That raises the same access prompt and stalls at "Resolve Package Graph". `-packageAuthorizationProvider netrc` skips it; every package is public.

Build in a Herdr pane the mini's Terminal started, not over SSH: an SSH session can't reach the keychain, and `codesign` fails with errSecInternalComponent.

```bash
cd ~/Projects/VoiceInk
xcodebuild -project VoiceInk.xcodeproj -scheme VoiceInk -configuration Release \
  -derivedDataPath "$PWD/.local-build" -xcconfig LocalBuild.xcconfig \
  CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO CODE_SIGNING_ALLOWED=YES DEVELOPMENT_TEAM= \
  CODE_SIGN_ENTITLEMENTS="$PWD/VoiceInk/VoiceInk.local.entitlements" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) LOCAL_BUILD' \
  -skipPackagePluginValidation -skipMacroValidation \
  -disableAutomaticPackageResolution -onlyUsePackageVersionsFromResolvedFile \
  -packageAuthorizationProvider netrc build
#   after a merge that changes Package.resolved, drop the two package-resolution flags (keep netrc)
APP=.local-build/Build/Products/Release/VoiceInk.app
codesign --force --deep --options runtime --entitlements VoiceInk/VoiceInk.local.entitlements \
  -s "Developer ID Application: Christopher Robinson (CCYV5HQZCM)" $APP
codesign --verify --deep --strict $APP && codesign -dvv $APP 2>&1 | grep -E "^Authority=Developer ID|TeamIdentifier"
#   must show Developer ID / CCYV5HQZCM; ad-hoc would reset permissions. spctl says "Unnotarized": fine for a local build
osascript -e 'quit app "VoiceInk"'; sleep 2
rm -rf /Applications/VoiceInk.app && ditto $APP /Applications/VoiceInk.app
open /Applications/VoiceInk.app
defaults write com.prakashjoshipax.VoiceInk SUEnableAutomaticChecks -bool false   # belt-and-suspenders vs Sparkle
```

## Permissions (one-time per machine)

The app is signed with the **Developer ID Application** cert (team `CCYV5HQZCM`), so permissions persist across rebuilds. The switch from Apple Development (2026-11-08) needed one re-grant. The previous build is kept at `~/Backups/voiceink-mini-2026-11-08/VoiceInk-before-devid.app`.

If you ever need to reset (e.g. new machine):
```bash
tccutil reset Accessibility com.prakashjoshipax.VoiceInk
tccutil reset ScreenCapture com.prakashjoshipax.VoiceInk
```
Then grant Accessibility and Screen Recording in VoiceInk → Permissions.

## Xcode Version

Xcode 27.0 on macOS 26.7.1 builds upstream unmodified (verified 2026-10-13).

## After a merge: model files

A FluidAudio bump can change which model files count as "downloaded", and the app then reports an already-downloaded model as missing ("'Parakeet V3' is not available for the Dictation mode"). **Fix: Manage AI Models → Download on that model.** When the model files already exist the download keeps them and only fetches what is new (2.21 needed VAD `silero-vad-unified-256ms-v6.2.1` in a new `FluidAudio/Models/silero-vad/` folder and `JointDecisionv3.mlmodelc`). Don't hand-place files: the on-disk folder is `Repo.folderName`, which differs from the Hugging Face repo name (`silero-vad`, not `silero-vad-coreml`), and guessing it cost a round trip on 2026-10-13.

## External Dependents (don't break)

- **notes4chris** reads the downloaded whisper model file at `~/Library/Application Support/com.prakashjoshipax.VoiceInk/WhisperModels/ggml-large-v3-turbo.bin` — never clean that directory.
