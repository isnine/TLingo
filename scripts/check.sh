#!/bin/bash
#
# One entry point for the checks agents, humans, and CI run.
#
#   scripts/check.sh repo       repository invariants (runs on Linux too)
#   scripts/check.sh lint       SwiftFormat and SwiftLint on Swift files changed since origin/main
#   scripts/check.sh test       ShareCoreTests on macOS; extra arguments go to xcodebuild,
#                               e.g. scripts/check.sh test -only-testing:ShareCoreTests/BidiTextTests
#   scripts/check.sh build-ios  the TLingo app with its watch app and extensions, for the iOS Simulator

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

xcode() {
    ./ci_scripts/generate-app-secrets.sh
    xcodebuild -project ios/AITranslator.xcodeproj -scheme TLingo -configuration Debug \
        -skipPackagePluginValidation -skipMacroValidation CODE_SIGNING_ALLOWED=NO "$@"
}

changed_swift_files() {
    git diff --name-only --diff-filter=d "$(git merge-base "${CHECK_BASE:-origin/main}" HEAD)" -- '*.swift'
}

command="${1:-repo}"
shift || true

case "$command" in
    repo)
        python3 scripts/verify_repo.py
        ;;
    lint)
        files=()
        while IFS= read -r file; do files+=("$file"); done < <(changed_swift_files)
        if (( ${#files[@]} == 0 )); then
            echo "No Swift changes to lint."
            exit 0
        fi
        swiftformat --lint "${files[@]}"
        swiftlint lint --strict "${files[@]}"
        ;;
    test)
        xcode -destination 'platform=macOS,arch=arm64' -only-testing:ShareCoreTests test "$@"
        ;;
    build-ios)
        xcode -destination 'generic/platform=iOS Simulator' build "$@"
        ;;
    *)
        sed -n '3,11p' "$0" >&2
        exit 64
        ;;
esac
