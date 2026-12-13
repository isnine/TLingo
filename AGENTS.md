# AGENTS.md

- Xcode project: `ios/AITranslator.xcodeproj`, scheme `TLingo`. Run `./ci_scripts/generate-app-secrets.sh` before first build.
- Cloudflare Worker (private repo, sibling `../TLingoServer`, entry `server/worker.ts`) owns all cloud model routing. For chat/model behavior, check `../TLingoServer/docs/architecture/contracts.md`.
- Run `python3 scripts/verify_repo.py`, `swiftformat --lint`, `swiftlint lint` on touched Swift files, and targeted `ShareCoreTests` on `TLingo`.
