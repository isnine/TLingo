# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [5.7.17] - 2026-12-21

### Improved

- [iOS] Add a Portrait size for Picture in Picture captions, with a live waveform in its status bar
- [iOS] Show how far behind Gemini Live captions and translations are
- [iOS] Give Gemini your languages for better recognition, and start each sentence of its captions on a new line
- [iOS] The best translation now gets a thumbs-up icon in the system translation panel. Tap the icon to see its scores (Premium)
- [iOS] Show more actions and simpler result cards in the system translation panel
- [iOS] Picture in Picture now opens even while realtime captions are still getting ready

### Fixed

- [Both] Tell you when a realtime recording cannot be saved to History
- [Both] Reconnect Gemini Live automatically when the connection drops
- [Both] Keep your actions when their file cannot be read once
- [Both] Stop Cohere model loads from cancelling each other

## [5.7.16] - 2026-12-12

### Improved

- [Both] Show Annual as the featured plan in the subscription screen, with the Lifetime offer countdown on its card
- [iOS] Suggest Voice Isolation for clearer realtime captions in noisy places
- [iOS] Download Cohere Transcribe from its tip in place, then switch to it once the session ends

### Fixed

- [iOS] Offer Retry and Open Settings when the introduction cannot load models or plans, and retry automatically when the connection returns
- [Both] Reload the model list automatically after the connection recovers and keep selected Pro models in sync

## [5.7.15] - 2026-12-11

### Added

- [iOS] Add an Apple Watch app that shows live captions, with a choice of realtime models
- [Both] Label who is speaking in realtime history
- [Both] Choose and reorder the actions shown in the action bar, with the rest kept under More

### Improved

- [iOS] Refresh the introduction with interactive translation and custom action examples
- [Both] Refine the subscription and trial experience
- [Both] Start ranking Best Result First as soon as two translations arrive, with an explanation in Result Options
- [Both] Improve automatic language detection and swapping, and tap the Best Result badge to see accuracy and naturalness scores
- [iOS] Combine speaker identification and Cohere re-transcription in realtime history into one Improve menu
- [iOS] Side-by-side PiP captions and a Large PiP size
- [Both] Upgrade cloud recognition to Gemini Transcribe Live 1
- [Both] Adopt Cohere Transcribe 2 Nano with pseudo-streaming and streamline realtime models
- [Both] Commit agreed Cohere sentences early and stop repeating reworded captions
- [Both] Download recognition models from an accelerated CDN and show where each download comes from
- [Both] Redesign the action editor with highlighted placeholders that can be inserted with a tap
- [Both] Show more of each recent translation in its one-line preview

### Removed

- [Both] Remove voice actions

## [5.7.14] - 2026-12-09

### Improved

- [Both] Rename the Realtime tab to Speech
- [Both] Mark Parakeet Unified as the recommended recognition model and show where each model downloads from
- [Mac] Start new installs on Apple Speech so realtime translation works without a model download
- [Mac] Show available memory and a Refresh button when memory pressure blocks realtime translation
- [Both] Put full dictionary entries ahead of one-word translations for word lookups in Best Result First
- [Both] Confirm copies with a checkmark and haptic, and animate the language swap button
- [Mac] Match the sidebar, debug log, and history chats to the paper palette, with icons in the theme accent
- [Mac] Capture Mac Audio without the Screen & System Audio Recording permission
- [Mac] Show realtime captions side by side, with each sentence aligned to its translation
- [Mac] Redesign floating captions for readability over any background
- [Both] Pass the chosen source language to Gemini Live Translate for more accurate transcripts

### Fixed

- [Both] Stop realtime captions and translations from flickering or disappearing while speech is still being recognized
- [Both] Let Apple and Gemini speech recognition start under memory pressure
- [Both] Split long Gemini Live speech at sentence ends so captions keep pace with the translation
- [Both] Use installed Apple translation languages without prompting to download them again

## [5.7.13] - 2026-12-08

### Added

- [Both] Send feedback by email with diagnostic logs attached automatically
- [Both] Rate TLingo on the App Store from Settings
- [Both] Rank multiple translation results automatically and mark the best match with a new Best Result First order

### Improved

- [Both] Move retired free cloud models to the current Free model

### Fixed

- [iOS] Show onboarding for Pro installs

## [5.7.12] - 2026-12-05

### Improved

- [Both] Refresh the app with a warm paper palette in light and dark modes and a terracotta default accent
- [iOS] Emphasize the latest translation in bilingual live captions and improve low-volume microphone capture
- [iOS] Route Gemini Live speech translation directly through live caption lanes
- [iOS] Rework onboarding around multi-model translation and show all subscription plans on the upgrade screen

## [5.7.11] - 2026-12-02

### Added

- [iOS] Add Gemini Live Translate as a Premium realtime model, with optional spoken translation
- [iOS] Add Gemini 3.5 Transcribe Live as a Premium cloud recognition model
- [iOS] Pause Gemini Transcribe Live automatically after 30 seconds of silence

### Fixed

- [iOS] Keep your first words while the recognition model loads

## [5.7.10] - 2026-11-30

### Added

- [Both] Add a Monthly plan to the upgrade screen, with the Annual saving shown
- [iOS] Offer a one-time Lifetime discount when you close the upgrade screen

### Improved

- [iOS] Redesign onboarding as typewriter receipts and end it with a free trial offer
- [iOS] Move the language bar into the top bar on Home

## [5.7.9] - 2026-11-27

### Added

- [Both] Add Parakeet Unified for more accurate English live captions with punctuation
- [iOS] Suggest Parakeet Unified when you start English live captions

### Improved

- [iOS] Switch between Text and Realtime at the top of Home, with the language bar right below
- [iOS] Keep first-run onboarding focused on setting up translation for selected text

### Fixed

- [iOS] Make onboarding buttons respond across their full width on iPad

## [5.7.8] - 2026-11-24

### Improved

- [Both] Refine model comparison and app icons

### Fixed

- [Both] Keep a finished translation in place instead of rebuilding it sentence by sentence
- [iOS] Stop the bottom input bar from repeatedly fading in and out when expanding long comparisons while loading
- [Both] Keep the result options footer in place instead of drifting across cards when toggling model comparison

## [5.7.7] - 2026-11-18

### Added

- [Both] Show original and translated live captions in separate panes

### Improved

- [Both] Show the first part of a text translation sooner and keep results updating smoothly when several models stream at once
- [iOS] Keep expanded model comparisons responsive while results are streaming
- [Both] Keep long live caption sessions responsive and make large history transcripts smoother to scroll

### Fixed

- [iOS] Restore the Live Translate button in narrow iPad Split View and keep chats open when resizing
- [Mac] Keep prompt editing stable while composing with an input method

## [5.7.6] - 2026-11-14

### Added

- [Both] Choose a reading font and size for translation results, with a live preview
- [Both] Import your own TTF or OTF fonts for translation results
- [Both] Send feedback and up to four screenshots from Settings
- [Both] Send crash diagnostics automatically on a later launch, without linking them to an account
- [Both] Show source and translated realtime captions in separate panes

### Improved

- [Both] Offer Email Support separately from in-app feedback
- [Both] Mark automatically detected source languages with a clear label
- [Both] Show the models that will actually run in the model picker, keeping premium selections for later
- [Both] Open the paywall directly from the quick panel when a premium model is locked
- [Both] Show every text selection action in the toolbar instead of hiding extras
- [Both] Move Apple Translate's downloaded language count onto its model row
- [iOS] Collapse and expand translation results in the system translation sheet
- [Both] Copy translated text when replacing the original
- [Mac] Keep chat input stable while composing with an input method
- [Mac] Replace editable selected text with the translation from the selection popup
- [Both] Refine language selection when the input mixes languages
- [Both] Localize language selection shortcuts
- [Both] Refine compact result action chips
- [Both] Refine realtime captions and history
- [Mac] Refine selection popup handling and resizing
- [Both] Speed up long realtime caption sessions and scrolling through large history transcripts
- [Both] Update the premium models listed on the paywall

### Fixed

- [Both] Switch free AI models directly without getting stuck in selection alerts
- [Both] Run the free AI model when a lapsed membership still has premium models selected
- [Both] Open new chats on a usable model when the saved chat model is premium
- [Both] Retry from the no-model error card
- [Both] Keep the cached model list when the server returns an empty catalog
- [Both] Detect Japanese correctly when source and target languages are automatic
- [Both] Convert between Traditional and Simplified Chinese locally with Apple Translate
- [Both] Preserve clearly identifiable Chinese scripts during automatic language detection
- [Mac] Keep notch captions visible while realtime translation is paused
- [Mac] Avoid showing the selection trigger when dragging controls or windows
- [Mac] Replace selected text only when the same selection is still focused
- [Both] Restore caption popover linking
- [Both] Validate configuration more reliably and handle network responses better
- [Both] Keep CJK streaming transcripts, SSE line separators, and Chinese Microsoft Translate language codes accurate
- [iOS] Restore the Live Translate button in compact iPad Split View and keep active chats open when resizing
- [Mac] Keep prompt editing stable while composing with an input method and ignore restored clipboard snapshots
- [Both] Highlight the {appLanguage} prompt token and protect active realtime sessions while deleting history

### Changed

- [Both] Show only annual and lifetime plans on the App Store paywall

## [5.7.5] - 2026-11-12

### Added

- [Both] Send feedback and up to four screenshots from Settings
- [Both] Send crash diagnostics automatically on a later launch, without linking them to an account

### Improved

- [Both] Offer Email Support separately from in-app feedback
- [Both] Mark automatically detected source languages with a clear label
- [Both] Show the models that will actually run in the model picker, keeping premium selections for later
- [Both] Open the paywall directly from the quick panel when a premium model is locked
- [Both] Show every text selection action in the toolbar instead of hiding extras
- [Both] Move Apple Translate's downloaded language count onto its model row
- [iOS] Collapse and expand translation results in the system translation sheet
- [Both] Copy translated text when replacing the original
- [Mac] Keep chat input stable while composing with an input method
- [Mac] Replace editable selected text with the translation from the selection popup
- [Both] Refine language selection when the input mixes languages
- [Both] Localize language selection shortcuts
- [Both] Refine compact result action chips
- [Both] Refine realtime captions and history
- [Mac] Refine selection popup handling and resizing

### Fixed

- [Both] Switch free AI models directly without getting stuck in selection alerts
- [Both] Run the free AI model when a lapsed membership still has premium models selected
- [Both] Open new chats on a usable model when the saved chat model is premium
- [Both] Retry from the no-model error card
- [Both] Keep the cached model list when the server returns an empty catalog
- [Both] Detect Japanese correctly when source and target languages are automatic
- [Both] Convert between Traditional and Simplified Chinese locally with Apple Translate
- [Both] Preserve clearly identifiable Chinese scripts during automatic language detection
- [Mac] Keep notch captions visible while realtime translation is paused
- [Mac] Avoid showing the selection trigger when dragging controls or windows
- [Mac] Replace selected text only when the same selection is still focused
- [Both] Restore caption popover linking
- [Both] Validate configuration more reliably and handle network responses better

### Changed

- [Both] Show only annual and lifetime plans on the App Store paywall

## [5.7.4] - 2026-11-12

### Added

- [Both] Support custom OpenAI-compatible endpoints
- [Both] Customize realtime caption fonts, spacing, and colors
- [Mac] Adjust floating caption background opacity

### Improved

- [Both] Sync custom endpoints with iCloud Keychain
- [Mac] Move model picker to the quick panel footer and show the run hint beside the placeholder
- [Both] Show first completed result first by default
- [Both] Remember caption display mode across realtime sessions
- [Both] Show model download speed, remaining time, and clearer retry guidance

### Fixed

- [Both] Open What's New at half height without clipped buttons
- [iOS] Keep Picture in Picture captions ready when switching to the background
- [iOS] Keep the newest bilingual caption pair visible in compact Picture in Picture

## [5.7.3] - 2026-11-01

### Improved

- [iOS] Kept iPhone Audio recognition and History running in the background even when Picture in Picture is off.
- [iOS] Kept microphone and iPhone Audio sessions through screen lock and interruptions, resuming when iOS allows.
- [iOS] Continued local speech model downloads in the background with system progress.
- [iOS] Improved long-session performance for realtime captions and Picture in Picture.

### Fixed

- [iOS] Preserved faint speech during realtime capture.

## [5.7.2] - 2026-11-01

### Added

- Added an in-app summary of what's new after updates.

### Improved

- [iOS] Made realtime input and speech recognition options easier to find, and enabled transcription-only mode for iPhone audio.
- [iOS] Added adjustable caption font, text size, and line spacing for Realtime and Picture in Picture.
- [iOS] Enabled downloaded local speech recognition models for iPhone Audio, with automatic Apple Speech fallback.
- [iOS] Checked and downloaded Apple Translate language packs before Realtime starts, with clearer setup guidance.
- [iOS] Opened the saved Realtime session directly from the History notice.
- [iOS] Improved microphone input reliability and realtime caption updates.
- Updated realtime translation provider options.

## [5.7.1] - 2026-10-30

### Changed

- Refreshed App Store titles, subtitles, and keywords.
- Refined Chinese wording for additional models.

## [5.7.0] - 2026-10-27

### Changed

- Prepared App Store product pages for text, iPhone audio, and microphone translation.
- Added screenshot fixtures for video and travel examples; app features are unchanged.

## [5.6.1] - 2026-10-24

### Added

- [iOS] Added first-run scenario choices with guided Realtime setup, and a Settings action to replay onboarding.
- [iOS] Added transcription-only realtime history on iPhone Audio.

### Fixed

- Preserved valid Premium access when StoreKit temporarily returns no entitlements.

### Improved

- [iOS] Added a playable sample to iPhone Audio onboarding and defaulted Realtime setup to the app language.
- Stabilized realtime captions during translation updates and added pause-based sentence breaks.
- Clarified recognition model loading status and kept untranslated sessions readable in History.

### Removed

- Removed the Direct (Developer ID + Sparkle) macOS build, email sign-in, and website purchase restore. Premium now comes only from App Store subscriptions.

## [5.6.0] - 2026-10-20

### Added

- [iOS] Re-enabled iPhone Audio realtime input on iOS, with live captions in Picture in Picture.

### Improved

- New installs start with Microsoft Translate and the first free AI model enabled, and results default to model list order.
- The model button leads with the first selected model in list order, shown as "<model> +N" on every platform.
- Refined Quick Panel controls and the realtime entry with a waveform.
- Updated localized strings.

### Fixed

- [Mac] Kept macOS global shortcuts separate per app and paused them while recording a new shortcut.

## [5.5.9] - 2026-10-16

### Added

- Added photo text translation on iOS and a vocabulary list with flashcard review and plain-text export.
- Added a realtime Live Activity and control, plus a Helper selection action toolbar on macOS.
- [Mac] Added a centered Quick Panel on macOS with a configurable shortcut, inline actions, and results that hand off to the main window.

### Improved

- Put AI Models first in the model picker, with premium models first for members until the user sets a custom order.
- Moved model reordering into the model picker sheet, with its own reset and done actions.
- Refined History audio playback with a waveform timeline, spoken-word highlighting, and word-level seeking.
- Unified the language catalog with a searchable picker and refined translation results, settings, and macOS navigation.
- Kept realtime running in the background, synced Picture in Picture pause state, and improved long-session performance.

### Fixed

- Stabilized realtime captions, stop timing, caption alignment, macOS caption scrolling, and speech model downloads.
- Allowed more Apple Speech languages and repaired Apple Translate download routing.
- Preserved IME composition and translation input, surfaced manual OAuth refresh failures, and kept vocabulary changes consistent.

## [3.8.6] - 2026-10-14

### Added

- Added photo text translation on iOS and a vocabulary list with flashcard review and plain-text export.
- Added a realtime Live Activity and control, plus a Helper selection action toolbar on macOS.
- Added screen recording diagnostics, signposts, and MetricKit reports.

### Improved

- Listed free and premium models together under AI Models, with premium models first for members until the user sets a custom order.
- Unified the language catalog with a searchable language picker and refined result cards, word-level diff colors, and loading states.
- Kept realtime running in the background, synced Picture in Picture pause state, and sped up long realtime sessions.
- Refined realtime model selection, History rows, settings and model panels, and the macOS menu bar, sidebar, and inspector.
- Localized vocabulary, photo, and widget copy.

### Fixed

- Allowed Apple Speech languages beyond the common list and repaired Apple Translate download routing.
- Stabilized realtime captions, stop timing, caption alignment, macOS caption scrolling, and speech model downloads.
- Kept IME composition when results clear and preserved Home input and request context.
- Surfaced manual OAuth refresh failures and kept vocabulary changes consistent.

## [3.8.5] - 2026-10-08

### Added

- Added customizable model ordering and a standalone macOS text selection helper with optional popup input.
- Added a Debug translation timing benchmark.
- Added Picture in Picture for realtime captions.
- Added an App Store review request after a streak of successful translations.

### Improved

- Unified Quick Translator results and result preferences.
- Added a Grammar Check trial to onboarding and kept Continue under user control after opening the translation extension.
- Improved trial celebration feedback, Helper status indicators, app location display, and handoff feedback.
- Refreshed Premium model descriptions and localized result labels and trial instructions.
- Improved macOS realtime permission guidance and cloud data-sharing disclosure.
- Simplified action configuration, reordered default model sections, and sorted failed model results last.
- Verified Premium access with StoreKit transactions and DeviceCheck-registered trials, and showed trial quota errors.
- Sent a detailed client User-Agent and a device usage subject fallback.

### Fixed

- Kept the primary translation result stable and added word options after lookup fallback.
- Improved realtime partial scheduling and separated source text in prompts.
- Kept IME composition intact in the text editor, stabilized settings navigation, and extended action chip scrolling to the edges.

## [3.8.4] - 2026-10-01

### Added

- Added a deep link that opens the realtime speech recognition model picker.
- Added optional text popup input from the standalone TLingoHelper on macOS.

### Improved

- Improved speech model download buttons and progress, and history browsing.
- Clarified cloud translation data sharing and renewed consent for the updated provider disclosure on macOS.
- Added a shortcut to word options when a lookup falls back to translation.

### Fixed

- Fixed blank Markdown frames and unstable ordering of the first translation result.

## [3.8.3] - 2026-09-30

### Added

- Added Tab as a keyboard shortcut to swap source and target languages in the main app and Quick Translator.
- Added local speech recognition model options and live audio level and latency indicators for realtime translation.

### Improved

- Improved adaptive iPhone Duo layouts, realtime captions, translation controls, model selection, and translation history playback.

## [3.8.2] - 2026-09-19

### Added

- Added GPT-5.6 for Premium translation.
- Added Microsoft Translate as a direct translation option.

### Improved

- Refreshed cloud model choices and model labels.
- Updated compatibility with Xcode 27 and refined iOS navigation.
- Improved macOS language search, keyboard selection, and diagnostic log exports.

### Fixed

- Centered the audio playback button in the macOS text-selection popup.
- Kept configuration changes in sync after repeated saves.
- Prevented delayed sign-in responses from restoring a previous account.
- Improved subscription synchronization when billing data is incomplete.

## [3.8.1] - 2026-09-14

### Improved

- Updated compatibility with Xcode 27 and refined the iOS 27 Chat tab.
- Adopted native navigation controls for iOS text and realtime translation.
- Improved macOS language search and keyboard selection.
- Added a local diagnostic log viewer and improved feedback log exports.

## [3.8.0] - 2026-09-06

### Added

- Added Microsoft Translate as a direct translation option.

### Improved

- Updated cloud model choices and made model labels easier to read.

### Fixed

- Kept configuration changes in sync after repeated saves.
- Prevented delayed sign-in responses from restoring an old account after sign-out or account changes.
- Improved subscription synchronization when billing data is incomplete.

## [3.7.9] - 2026-08-30

### Improved

- Simplified realtime translation setup by removing retired Azure-only recognition and translation options.
- Refined macOS onboarding and Direct update controls.

### Fixed

- Migrated saved realtime configurations from retired Azure options to supported defaults.

## [3.7.8] - 2026-08-26

### Added

- Added an option to replace selected text with its translation in supported macOS apps.

### Improved

- Refreshed translation onboarding copy and language-switching behavior.

## [3.7.7] - 2026-08-22

### Added

- Added Apple Private Cloud Compute as an Apple Intelligence model option.
- Added a guided macOS onboarding flow with text-selection trials and Premium setup.

### Improved

- Streamlined macOS permission setup and refined selected-text translation controls.
- Made Apple Intelligence model availability clearer.

### Fixed

- Restored stable MOSS speaker labels in realtime history.

## [3.7.6] - 2026-08-21

### Fixed

- Preserved Direct membership through OAuth refresh failures until the saved membership expiry.

## [3.7.5] - 2026-08-21

### Improved

- Refined macOS onboarding layout and permission setup.
- Clarified Grammar Check's final translation in the app language.

### Fixed

- Persisted the text-selection popup position and size.

## [3.7.4] - 2026-08-19

### Improved

- Streamlined macOS Accessibility and screen recording permission setup.

### Fixed

- Restored stable speaker names for MOSS realtime history records.

## [3.7.3] - 2026-08-01

### Fixed

- Hardened model catalog validation.
- Prevented corrupted realtime history data from deleting audio recordings.

## [3.7.2] - 2026-07-27

### Fixed

- Fixed Direct release builds that validate the MLX package plug-in.

## [3.7.1] - 2026-07-26

### Added

- Added realtime translation latency visibility.

### Improved

- Expanded realtime recognition and audio workflows.
- Used the app language for analysis and localized latency presentation.
- Refined Apple Translate route selection.

### Fixed

- Hardened realtime translation pipeline reliability.

## [3.7.0] - 2026-07-21

### Added

- Added speaker-aware realtime history audio reconstruction on supported Apple
  Silicon Macs.

### Improved

- Reduced the iOS app size by excluding macOS-only speech dependencies.
- Added keyboard playback control for realtime history audio.

### Fixed

- Allowed supported Apple Translate language pairs to start before their
  language packs finish downloading.
- Limited MOSS history reconstruction to supported Apple Silicon Macs.

## [3.6.0] - 2026-07-17

### Added

- Added a dedicated Chat tab with saved conversation history.
- Added safer conversation replacement while a response is streaming.

### Improved

- Improved conversation history snapshots, model selection, and streamed
  reasoning/content presentation.
- Improved model refresh, entitlement handling, localization, and support copy.

## [3.5.4] - 2026-07-15

### Improved

- Refined history chat presentation, model selection, and toolbar placement.

## [3.5.3] - 2026-07-14

### Fixed

- Prevented the macOS app from repeatedly requesting access to data from other
  apps when loading the model cache.

## [3.5.2] - 2026-07-14

### Fixed

- Fixed production APNs configuration for push notifications.

## [3.5.1] - 2026-07-14

### Added

- Added offline translation with Apple Translate and supported on-device Apple
  Foundation Models.
- Added Polish and Malay localization coverage.

### Improved

- Improved streamed Markdown rendering for conversations.
- Refreshed app and marketing localization coverage.

### Fixed

- Improved realtime session stability by keeping websocket tasks explicitly
  owned.

## [3.5.0] - 2026-07-13

### Added

- Added generated titles and per-track copy actions for realtime history.
- Added a locale-aware iOS App Store screenshot pipeline for all supported
  languages, including the connected editorial screenshot editor.

### Improved

- Preserved realtime history titles during autosave merges.
- Kept realtime translation lanes recoverable after a successful translation
  when a later language-pack error occurs.
- Refined realtime history track presentation and bilingual copy behavior.

## [3.4.35] - 2026-07-10

### Added

- Added App Store event deep linking into Realtime translation.

## [3.4.34] - 2026-07-10

### Improved

- Split sidebar history into text and realtime sections with incremental loading.
- Preserved realtime history transcription model metadata during audio post-processing.

### Fixed

- Kept realtime history microphone translation moving after transient segment translation failures.

## [3.4.33] - 2026-07-09

### Improved

- Refined realtime history caption switching, microphone processing progress, and audio/LRC export.

## [3.4.32] - 2026-07-06

### Added

- Saved Markdown annotations on history records and realtime transcript cells.

### Improved

- Sent macOS chat messages with Shift+Return.

## [3.4.31] - 2026-07-04

### Improved

- Refined realtime caption alignment and history audio reprocessing.
- Refreshed localized translation workflow copy.

## [3.4.30] - 2026-07-03

### Added

- Added support for local realtime recognition models.
- Persisted audio with realtime history sessions.

### Improved

- Matched realtime toolbar and sidebar backgrounds with the surrounding app chrome.
- Updated internal agent workflow and lint guidance.

### Fixed

- Reset history detail view identity when switching sessions.

## [3.4.29] - 2026-07-02

### Improved

- Rendered rich Markdown, diff, and follow-up result content more clearly.
- Refined macOS navigation and conversation inspector presentation.

### Fixed

- Prevented repeated realtime caption start requests while startup is still loading.

## [3.4.28] - 2026-06-26

### Fixed

- Kept premium model access stable in translation extensions.
- Kept TestFlight premium overrides available inside app extensions.
- Prevented stale Direct refresh-token replays from signing out active devices.

## [3.4.27] - 2026-06-25

### Added

- Added realtime history sessions with structured transcript details.

### Improved

- Refined premium model selection and visibility.
- Improved realtime caption presentation and model selection polish.

### Fixed

- Kept speech analyzer startup asynchronous.
- Reduced false unexpected speech end reports during realtime sessions.
- Hardened realtime captions and localization.

## [3.4.26] - 2026-06-21

### Improved

- Refined realtime Mac audio setup guidance and notch caption display.
- Improved entitlement status labels for debug and TestFlight premium access.

## [3.4.25] - 2026-06-20

### Improved

- Refreshed app localizations across realtime, paywall, settings, provider, and service messages.

## [3.4.24] - 2026-06-19

### Added

- Added diagnostic log export and a faster onboarding feedback shortcut.

### Improved

- Refined Mac settings organization and realtime caption controls.
- Feedback diagnostics now produce cleaner logs with quieter successful network entries.
- Documented the Direct auth and release install flow.

### Fixed

- Hardened OAuth refresh handling.
- Polished the macOS selection popup footer layout.

## [3.4.23] - 2026-06-16

### Added

- Added scroll controls for realtime notch captions.

### Improved

- Refined realtime notch captions for compact inactive states and built-in MacBook notch displays.
- Realtime capture and recognition interruptions now surface actionable recovery messages.

## [3.4.22] - 2026-06-15

### Added

- Added realtime caption notch mode.

### Fixed

- Kept the macOS translation window width stable across updates.
- Kept the composer centered while typing.
- Refined realtime transcript revision matching for Chinese recognition updates.

## [3.4.21] - 2026-06-13

### Improved

- Refined purchase management, feedback collection, and translation input ergonomics.
- Retired the legacy Azure gateway path in favor of the current cloud proxy.

### Fixed

- Hardened OAuth refresh handling against replayed refresh requests.

## [3.4.20] - 2026-06-12

### Improved

- Premium model trial choices now stay visible in conversation flows and prompt non-Pro users to upgrade when needed.
- Default translator onboarding copy and layout now better match the real setup and trial flow.
- Refreshed App Store metadata for the current release.

## [3.4.19] - 2026-06-12

### Added

- Onboarding now includes a premium model trial sheet and trial bypass support in the LLM proxy.

### Improved

- Default translation onboarding now reuses the extension UI, supports expanded trial model coverage, and has clearer localized model loading copy.

### Fixed

- Onboarding paywall dismissal now closes cleanly.

## [3.4.18] - 2026-06-10

### Improved

- Onboarding now wakes up correctly when starting a default-translation premium trial.

## [3.4.17] - 2026-06-08

### Improved

- Onboarding now plays the success celebration and rating prompt after starting a premium trial, matching the standard "Start translating" flow.

## [3.4.16] - 2026-06-08

### Fixed

- Direct release workflow now builds on the `macos-26` runner so the macOS 26 SDK deployment target resolves correctly.
- Direct release signing now adds the temporary keychain to the search list so `xcodebuild` can locate the Developer ID Application identity during archive.

## [3.4.15] - 2026-06-08

### Changed

- Direct release workflow now runs on GitHub-hosted macOS runners and retries notarization on transient network failures.

## [3.4.14] - 2026-06-08

### Added

- New default translation onboarding flow guides first-time setup.
- Onboarding now offers a premium model trial, with free trial duration shown on the paywall.

### Improved

- Reworked the onboarding premium upsell for a clearer experience.
- Refined the iPad and composer UI.

## [3.4.13] - 2026-06-04

### Added

- Premium gating now protects paid translation features across app workflows.
- Direct builds now expose update controls from the app toolbar.

### Improved

- Apple Translate timeout handling is more resilient.
- Built-in action prompts are clearer and more consistent.

## [3.4.12] - 2026-06-04

### Improved

- Realtime captions update more smoothly and show language direction more clearly in multi-model snapshots.
- Home controls are easier to reach, with model selection kept near the input and selected action chips kept in view.
- Refreshed the App Store presentation with updated naming and subtitle metadata.

### Fixed

- Stabilized realtime captions during longer sessions.

## [3.4.11] - 2026-06-03

### Improved

- Spotlighted Realtime translation: speak and watch live bilingual captions appear as you talk.
- Refreshed the App Store presentation with new screenshots and release notes.

## [3.4.10] - 2026-06-03

### Improved

- iOS onboarding now introduces Premium more clearly for new users.
- iPhone tab action opens the primary translation workflow more directly.
- Expanded language picker coverage with more regional language options.

## [3.4.9] - 2026-06-03

### Added

- Search field in the language picker to quickly find a language.

### Improved

- Unified the language selection and swap controls across text and realtime translation.
- Realtime captions can optionally show the original untranslated text alongside the translation.
- Smoother realtime caption rendering and incremental updates.

## [3.4.8] - 2026-06-02

### Added

- Automatic source language detection for more accurate translations.
- Tap a translation result on iPhone to open a detailed view.

### Improved

- macOS: Actions and Models now open from Home and Settings instead of the sidebar, with the model picker in the Home toolbar.
- Refined the language switcher and selector UI.
- Realtime now remembers caption visibility and has smoother incremental translation.
- Polished the satisfaction prompt.

## [3.4.7] - 2026-06-01

### Added

- Translation prompts now include the source language for more accurate results.
- The prompt editor highlights `{text}`, `{sourceLanguage}`, and `{targetLanguage}` placeholders.

### Improved

- Simplified the iOS model selection UI.
- Refined the realtime language picker behavior.
- Reorganized the built-in custom actions.

### Fixed

- Hardened realtime speech startup.

## [3.4.6] - 2026-05-30

### Added

- iOS realtime microphone support.

### Improved

- Refreshed the app UI with updated Liquid Glass styling.
- Removed the realtime caption text outline.

### Fixed

- Realtime start blockers now show actionable explanations.
- Apple Translate realtime startup now checks installed language packs before starting.

## [3.4.5] - 2026-05-28

### Added

- Floating caption controls can close and clear the current realtime caption session.

### Improved

- Pending realtime translations are preserved in history before finalization.

## [3.4.4] - 2026-05-28

### Added

- Azure GPT Realtime translation provider with streaming translation-only output and synthesized voice playback.

## [3.4.3] - 2026-05-27

### Improved

- Unified realtime caption visibility between the menu bar toggle and the in-view toggle so hiding captions no longer pauses recognition.

### Fixed

- Preserved cached translations for multi-sentence committed segments instead of clearing them on the next update.

## [3.4.2] - 2026-05-27

### Added

- Azure Whisper realtime captioning.

## [3.4.1] - 2026-05-27

### Added

- Floating realtime caption control for starting, pausing, and resuming recognition.

## [3.4.0] - 2026-05-27

### Added

- Realtime translation tab.
- Admin usage dashboard.
- DeepSeek V4 Flash provider option.

### Changed

- Prefer Chrome plugin for browser automation guidance.

## [3.3.5] - 2026-05-24

### Changed

- Bumped the app marketing version to 3.3.5 and documented the release tag/version match requirement.

## [3.3.3] - 2026-05-17

### Changed

- Release pipeline now runs on a self-hosted macOS runner (replaces GitHub-hosted `macos-26`) to avoid CI minute exhaustion. Xcode is selected via `DEVELOPER_DIR` instead of `sudo xcode-select`, so the same workflow works on either runner type.

## [3.3.2] - 2026-05-17

### Fixed

- Direct build failed to compile (`v3.3.1` CI was red) because `.pricing` no longer refers to an enum case after the `email` parameter was added. Call sites now pass `.pricing(email: nil)` explicitly; Swift enum cases cannot have parameter defaults.

## [3.3.1] - 2026-05-17

### Added

- Stripe-as-source-of-truth entitlement sync: hourly cron reconciles Supabase against Stripe, plus `/api/admin/active-users` and `/api/admin/sync-entitlements` admin endpoints. Entitlements are identified by `price.id`, so coupons / 100%-off promos resolve correctly.
- Subscribe-on-Web now carries the signed-in email through to Stripe Checkout so returning users skip the email-entry step.
- "Contact support" action on the paywall when signed in but no Stripe entitlement is found; the email is pre-populated with diagnostics.

### Changed

- Sidebar footer always shows the signed-in email (previously only when Pro), so users can tell which account "Restore" is checking.
- "Refresh subscription status" now always forces a network round-trip; previously the stale-token short circuit silently no-op'd when the access token hadn't expired.
- Paywall copy for the signed-in-but-not-Pro state explains the three likely causes (haven't subscribed, wrong email, not synced yet) instead of a single generic line.

### Fixed

- Lifetime purchase reconciliation no longer downgrades active lifetime rows to `status: "complete"`, which `getBillingStatus` would have read as not-Pro.
- Subscription reconciliation reads `current_period_end` from `subscription.items.data[0]` for the 2026-04 Stripe API where the field moved off the subscription root.
- Refund detection in the reconciliation path now mirrors `buildChargeRefundRevocation`: only full refunds revoke access; partial refunds keep the entitlement.

## [3.3.0] - 2026-05-17

### Added

- Web contact entry points and paywall polish.

## [3.2.9] - 2026-05-17

### Added

- Developer-mode runtime gate for the in-app network inspector.
- Resizable menu bar popover via a bottom drag handle (macOS).

### Changed

- Menu bar popover handoff, RTL text rendering, and width resize behavior.
- Resizable selection translation popup; added OAuth activation diagnostics.
- Friendlier Apple Translate extension prompt with edge-case debug output.
- Restructured Sentence Analysis prompt for clearer results.

### Removed

- GitHub Actions CI workflow to reduce Actions minutes usage.

## [3.2.8] - 2026-05-12

### Added

- Direct (macOS): the sidebar Premium row now shows the subscriber email
  in secondary text underneath the "Active" indicator, so users can see
  at a glance which account the current entitlement belongs to.

### Fixed

- Direct (macOS): when the OAuth activation callback arrives without a
  matching in-app PKCE flow (e.g. the user completed `/activate` purely
  on the website), the app now automatically presents the paywall so
  activation can be re-started in-app instead of silently failing.
  Cold-launch callbacks are also handled via a sticky flag so the prompt
  is not lost when the window has not yet mounted.

## [3.2.7] - 2026-05-12

### Fixed

- Direct (macOS): completing the web subscription flow no longer spawns a
  second TLingo window. The `tlingo-direct://oauth/callback` deeplink is
  now declared in `handlesExternalEvents`, so the existing window receives
  the callback instead of SwiftUI opening a fresh WindowGroup instance.

### Changed

- Direct (macOS): suppressed the Data Sharing Notice on first translation.
  Direct users explicitly chose a self-hosted/Developer-ID build, so the
  cloud-proxy consent prompt is not shown.

## [3.2.6] - 2026-05-12

### Changed

- Stripe subscription / refund / cancellation status now propagates to the
  Direct Mac app within at most 6 hours (or the next time the app comes to
  the foreground), instead of only at next launch. Concurrent refresh
  attempts coalesce so foreground transitions and the periodic ticker
  never issue duplicate `/oauth/token` round-trips.

### Fixed

- Post-checkout one-click activation now accepts trial entitlements stored
  with the legacy `on_trial` status (previously rejected with
  `no_active_entitlement`, forcing users into the OTP fallback).
- Refresh ticker no longer triggers unnecessary SwiftUI invalidations or
  `AppPreferences` disk writes when the entitlement is unchanged.

## [3.2.5] - 2026-05-12

### Changed

- Billing migrated from Dodo Payments back to Stripe (Checkout + Billing
  Portal). Email-first flow: anonymous buyers are resolved to a Supabase
  user via webhook find-or-create, returning subscribers reuse their
  existing Stripe customer.

### Added

- Zero-input post-checkout activation for the Direct build.

### Removed

- Legacy Supabase magic-link auth path.

## [3.2.4] - 2026-05-12

### Security

- Disabled the TestFlight double-tap "premium" backdoor in the Direct
  build. The version-label gesture is no longer registered there at all,
  and `StoreManager.toggleTestFlightPremium()` short-circuits with a log
  warning if invoked. The Direct channel's premium state is owned
  exclusively by the web entitlement (Supabase + Dodo).

### Fixed

- Direct build incorrectly fell through to the App Store StoreKit code path
  when Supabase secrets were not yet wired up in CI, leaving the legacy
  `is_premium_subscriber=true` from a prior App Store install in place. The
  Direct channel is now identified by an explicit `TLingoDistributionChannel`
  Info.plist marker injected via `Direct.xcconfig`, independent of any
  optional secrets.

### Added

- **Selection Translation** is now available in the Direct build. Enable it in
  Settings → "Text Selection Translation" and grant macOS Accessibility access
  when prompted. App Store sandbox forbids this capability so it remains
  Direct-only.

### Fixed

- Pro / premium status no longer leaks from a previous App Store install when
  switching to the Direct build at the same Bundle ID. The Direct build now
  ignores the legacy `is_premium_subscriber` UserDefaults key, purges any
  leftover values on first launch, and bridges the live web entitlement
  through `StoreManager` so existing UI (Settings accent picker, Models view,
  feedback subject) reflects the real Pro/Free state.

## [3.2.0] - 2026-05-10

### Added

- **TLingo Direct** — new macOS distribution channel signed with our Apple Developer ID
  and notarized by Apple. Available at <https://tlingo.zanderwang.com/download>.
- Sparkle 2 auto-update for the Direct build (EdDSA-signed appcast hosted on Cloudflare R2).
- Email OTP sign-in via Supabase, replacing StoreKit subscriptions for the Direct channel.
- Worker `/billing/{status,checkout,portal,webhook}` endpoints powering the web checkout
  flow (DodoPayments).
- "Check for Updates…" and "Sign In…" menu items in the macOS app menu (Direct only).
