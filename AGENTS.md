# AGENTS.md

- Xcode project: `ios/AITranslator.xcodeproj`, scheme `TLingo`. Run `./ci_scripts/generate-app-secrets.sh` before first build.
- Run `python3 scripts/verify_repo.py`, `swiftformat --lint`, `swiftlint lint` on touched Swift files, and targeted `ShareCoreTests` on `TLingo`.
