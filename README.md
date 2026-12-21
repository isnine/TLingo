# TLingo

TLingo is a SwiftUI translation app for iOS and macOS. It supports system translation, LLM providers, realtime captions, text-selection translation, and App Store subscriptions.

## Download

| Channel | Platform | Updates |
| --- | --- | --- |
| [App Store](https://apps.apple.com/app/id6754217103) | iOS, iPadOS, macOS | App Store |

## Requirements

- iOS 26.0 or macOS 26.0
- Xcode 27 (what CI builds with)

## Build

```bash
git clone https://github.com/isnine/TLingo.git
cd TLingo
./ci_scripts/generate-app-secrets.sh
open ios/AITranslator.xcodeproj
```

`generate-app-secrets.sh` writes the gitignored `ios/ShareCore/Configuration/AppSecrets.swift`. Without `TLINGO_*` environment variables it writes placeholders: the app builds and runs, but the hosted TLingo cloud models are unavailable. System translation and your own LLM providers still work. Set your own signing team on each target in Xcode to sign.

Main schemes:

- `TLingo`
- `TLingoTranslation`
- `TLingoHelper`
- `TLingoUITests`

## Repository

```text
ios/                Apple app, shared framework, extensions, watch app, and tests
scripts/            Checks, release notes, and asset pack tooling
ci_scripts/         Xcode Cloud automation
docs/               Legal policies (PrivacyPolicy.md, TermsOfUse.md)
design-system/      Design tokens and components
design-reference/   Onboarding mockups
```

[`AGENTS.md`](AGENTS.md) explains the targets, where each feature lives, and the rules for changing them.

The cloud Worker and Web frontend are maintained separately and are not part of this repository.

## Verification

```bash
scripts/check.sh repo        # repository rules, also on Linux
scripts/check.sh lint        # SwiftFormat and SwiftLint on changed files
scripts/check.sh test        # unit tests on macOS
scripts/check.sh build-ios   # the app with its watch app and extensions
```

GitHub Actions runs the same commands.

## License

TLingo's original source code is licensed under the GNU General Public License
version 3 only (`GPL-3.0-only`). See [`LICENSE`](LICENSE).

Third-party dependencies and materials remain subject to their respective
licenses.
