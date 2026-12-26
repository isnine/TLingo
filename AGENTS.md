# TLingo agent guide

The map for coding agents and people new to the repository. `CLAUDE.md` and `.github/copilot-instructions.md`
point here. Keep it true: change it in the same commit as the code it describes.

TLingo is a SwiftUI translation app for iOS 26 and macOS 26: text translation with several models side by side,
realtime captions, text selection on the Mac, a system translation extension, a watch app, and subscriptions.
The repository is public. Never commit keys, tokens or the generated `AppSecrets.swift`.

## Targets

Everything lives in `ios/`, in the project `AITranslator.xcodeproj` (scheme `TLingo`). Folders are Xcode
synchronized groups: adding, moving or deleting a file needs no project change. The exception is a file that the
helper, widget or watch target borrows from another folder; `project.pbxproj` lists those by path.

| Folder | Target | Notes |
| --- | --- | --- |
| `AITranslator/` | The app, iOS and macOS | Screens and windows; Mac menu bar, hot keys, `TextSelection/` |
| `ShareCore/` | Framework with nearly all logic and shared UI | Must not import `AITranslator` |
| `TranslationUI/` | System translation extension | `ExtensionCompactView` in ShareCore draws it |
| `TLingoBroadcastUpload/` | Broadcast extension, iPhone Audio captions | Tight memory limit: relays audio, or uses Apple Speech |
| `TLingoWidgets/` | Live Activity and Control Center button | Does not link ShareCore |
| `TLingoWatch/` | Watch app | Streams its microphone to the phone; shares `AITranslator/Watch/WatchRealtimeProtocol.swift` |
| `TLingoHelper/` | Mac helper distributed outside the App Store | Does not link ShareCore; borrows most of `AITranslator/TextSelection/`, built with `TLINGO_HELPER` |
| `TLingoAssetDownloader/` | Background Assets extension | Recognition models hosted by Apple |
| `ShareCoreTests/`, `TLingoUITests/` | Tests | Swift Testing; UI tests also take the App Store screenshots |

The app, watch and helper targets default to `@MainActor` isolation. **ShareCore does not**: say `@MainActor`,
`actor` or `nonisolated` yourself there. All targets use the Swift 5 language mode.

## Where to change what

| Subject | Start at (in `ios/ShareCore/` unless noted) |
| --- | --- |
| Text translation run | `UI/Home/HomeViewModel+Execution.swift` → `Networking/LLMService.swift`, `AppleTranslationService`, `FoundationModelService`, `MicrosoftTranslateService` |
| Structured model output | `Configuration/OutputType.swift`, `Networking/LLMService+Parsing.swift` |
| Actions and their JSON file | `Configuration/AppConfigurationStore.swift` (state), `AppConfiguration.swift` (format), `BuiltInActionCatalog.swift` |
| Model list and default choice | `Networking/ModelsService.swift`, `Configuration/ModelSelectionPolicy.swift` |
| User's own endpoint | `Networking/CustomEndpointService.swift` (one iCloud Keychain item) |
| Preferences | `Preferences/AppPreferences.swift` (App Group defaults) |
| Realtime session | `Realtime/Session/RealtimeSessionStore.swift` and its extensions, below |
| Recognition models and downloads | `Realtime/Recognition/RecognitionModelDescriptor.swift`, `RecognitionModelStore.swift` |
| History | `History/TranslationHistoryService.swift` (every read and write), `TranslationRecord.swift` |
| Premium | `StoreKit/StoreManager.swift` decides, `Entitlement.shared.isPro` is what the UI reads |
| Links | `Utilities/DeepLink.swift` (`tlingo://translate`, `tlingo://realtime`) |
| Text on screen | `ios/Localizable.xcstrings`: English plus 19 languages, every key translated in all of them |

### Text translation

`HomeView` → `HomeViewModel` → one run per enabled model. Cloud runs go through `LLMService` to the Worker or to the
user's endpoint; streamed chunks pass `StreamingUpdateCoalescer` before they reach the screen. Finished results are
saved with `TranslationHistoryService`.

### Realtime captions

`RealtimeSessionStore` owns the session that views observe. Its extensions split it by job: `+Recognition`,
`+Translation`, `+Captions`, `+History`, `+Delegates` (callbacks from other threads), `+Failures` (messages for the
user), `+GeminiLive`, `+IPhoneAudio` (iOS broadcast) and `+Lanes` (Mac).

- iPhone microphone and watch: capture → `RealtimeRecognizer` → `RealtimeIncrementalTranslationState` →
  `RealtimeTranslationScheduler`.
- Mac: `RealtimePipelineCoordinator` runs one `RealtimeLaneRuntime` per recognition and translation pair.
- iPhone Audio: the extension writes audio to `RealtimeAudioRelay` in the App Group and the app recognizes it. When the
  app's heartbeat stops, the extension recognizes on its own. Both sides report through `RealtimeBroadcastStateStore`.
- Gemini Live: `RealtimeGeminiSocketClient` opens a socket with a single-use token from the Worker and reconnects.

### Cloud Worker

The Worker is a private repository, `../TLingoServer` (entry `server/worker.ts`), and owns all model routing. Before
changing chat or model behavior, read `../TLingoServer/docs/architecture/contracts.md`. Build requests with
`URLRequest.cloudWorker(_:method:)`: the signature covers exactly the path you pass, without a `/api` prefix.

## Errors and logs

- Throw `HTTPStatusError` for a bad status; `URLSession.successfulData(for:)` does it for you. Skip cancelled work with
  `error.isCancellation`: it is not a failure to report.
- Handle an error where someone can act on it: tell the user, retry, or log it. Use `try?` only when a failure changes
  nothing, or when a log line next to it says what was lost.
- Create loggers with `Logger(category:)`. In realtime code use `RealtimeLog.log`, `warn` and, for lines that repeat
  with every caption, `trace`, which release builds drop. Filter Console by `[RT]` or `[RT][<stage>]`.
- **Never log what the user typed, said or named, their audio, or any key, token or signed URL.** Log
  `error.logSummary` for network errors, because a server's answer can repeat the user's text;
  `RealtimeLog.text(_:)` for captions; `ActionConfig.logName` for actions; `privacy: .private` when a name must appear.
- `NetworkSession.shared` records every request for the debug screens and the feedback mail, without tokens. Bodies are
  recorded in developer mode only. Send a request whose answer is a token through `URLSession.shared` instead.

## Do not break

Stored on people's devices or shared with other versions and the server. Changing one needs a migration:

- `StorageKeys` in `AppPreferences`, the App Group `group.com.zanderwang.AITranslator`, and Keychain service names.
- `TranslationRecord` and the `Codable` types stored inside it, `VocabularyEntry`, and the history and vocabulary paths.
- The actions JSON that people export (`AppConfiguration`), and built-in action IDs.
- Raw values of `RealtimeTranslationProvider`, and recognition model IDs.
- `WatchRealtimeRequest`/`WatchRealtimeReply` and `RealtimeBroadcastState`: the other side may be an older build.
- An unreadable user file is left where it is and logged, never replaced with defaults.

`scripts/verify_repo.py` enforces more: module boundaries, privacy manifests, one shared version number, release notes
in sync, and a few rules that keep `HomeViewModel` and `LLMService` fast. Its messages say what to do.

## Check your work

```bash
./ci_scripts/generate-app-secrets.sh   # once; writes placeholders when no keys are set
scripts/check.sh repo                  # repository rules; works on Linux
scripts/check.sh lint                  # SwiftFormat, and SwiftLint where installed, on files changed since origin/main
scripts/check.sh format                # let SwiftFormat fix those files; a failed lint in the cloud prints this as a patch
scripts/check.sh test                  # ShareCoreTests on macOS
scripts/check.sh test -only-testing:ShareCoreTests/DeepLinkTests
scripts/check.sh build-ios             # app, watch app and extensions
```

Without a Mac, push to a `claude/…` branch. GitHub Actions runs the same commands: `Verify` checks the repository rules
on Linux, and `Build and test` compiles both apps, runs the unit tests and lints on one Mac with Xcode 27. Each step has
its own result, so read the steps before you conclude what a red job means:

```bash
gh api "repos/isnine/tlingo/actions/runs?branch=<branch>&per_page=5" --jq '.workflow_runs[] | {id, name, status, conclusion}'
gh api repos/isnine/tlingo/actions/runs/<run>/jobs --jq '.jobs[] | .id, (.steps[] | {name, conclusion})'
gh api repos/isnine/tlingo/actions/jobs/<job>/logs | grep -E "error:|✘"
```

How that Mac stays fast, and what to keep in mind when you change it (`.github/workflows/build.yml`):

- It restores the build products of an earlier run and compiles only what changed. `scripts/stamp_sources.py` dates each
  file by its content, because Xcode would read the dates of a fresh checkout as changes.
- A new `Package.resolved` or Xcode starts from nothing and takes about 15 minutes instead of 3 to 5. To rule out a stale
  product, start the workflow by hand with `clean`:
  `gh api -X POST repos/isnine/tlingo/actions/workflows/build.yml/dispatches -f ref=<branch> -F 'inputs[clean]=true'`.
- GitHub's free Macs can take 5 to 15 minutes to arrive, so there is one job, not several. A job that ends after 15 minutes
  without any step never got a Mac; start it again: `gh api -X POST repos/isnine/tlingo/actions/runs/<run>/rerun-failed-jobs`.
- Pushes that change only Markdown, `docs/`, `design-system/` or `design-reference/` start `Verify` alone.

The two snapshot suites compare with images from before the paper palette (December 5) and fail until they are recorded
again; every other test should pass. After a deliberate visual change, record them on a Mac and look at each image before
you commit it:

```bash
TEST_RUNNER_SNAPSHOT_TESTING_RECORD=all scripts/check.sh test \
  -only-testing:ShareCoreTests/ResultRenderingSnapshotTests \
  -only-testing:ShareCoreTests/RealtimeLaneWorkspaceSnapshotTests
```

Xcode Cloud (`AITranslator | Release`) archives both platforms for the App Store and runs no tests. Nothing automated
covers microphone, broadcast, watch, purchases or on-device models: list what to try by hand.

## Delivery

| Zander says | Skill | Ends when |
| --- | --- | --- |
| 提交, 推送 | `clean-push` (a small change can use plain `git push`) | pushed |
| 发 TF, TestFlight | `clean-push-to-tf` | internal testers can install the build |
| 发版, 提审 | `asc-cloud-release` | the version is waiting for review |

The skills are installed on Zander's Mac. Read the one that applies before starting. Without them (a cloud agent), commit
and push, then say that the delivery still has to run on that Mac.

- Xcode Cloud builds on a tag, not on a branch push. Tag only for a delivery, with the version and a candidate number:
  `ios-5.7.19-rc1` builds iOS, `mac-5.7.19-rc1` builds the Mac app, and `5.7.19-rc1` builds both. Build only the platform
  that changed; it takes half the Cloud minutes. A `v*` tag also starts a Direct release, so don't create one for TestFlight or the App Store.
- Raise `MARKETING_VERSION` only when the App Store already has that version live, not on an ordinary push.

## Conventions

- Commits: `[Added|Improved|Fixed|Chore][iOS|Mac|Both] <Brief description>`. The tag feeds the release notes. Turn on the
  hooks with `git config core.hooksPath .githooks`.
- Release notes: edit `CHANGELOG.md` (each item starts with `[iOS]`, `[Mac]` or `[Both]`), then run
  `scripts/release_notes.py build`.
- Style: 4 spaces, 130 columns, sorted imports, English code and comments. A comment says why, not what.
- Text sizes and colors come from `DesignMetrics.swift` and `AppColors.swift`; `design-system/` holds the tokens.
- `AITranslator/UI/Settings/OtherAppsSupport.swift` is generated by a script outside this repository. Do not edit it.
- One implementation per concept. When you replace something, move every caller and delete the old version.
