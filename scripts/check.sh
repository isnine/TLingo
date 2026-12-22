#!/bin/bash
#
# One entry point for the checks agents, humans, and CI run.
#
#   scripts/check.sh repo       repository invariants (runs on Linux too)
#   scripts/check.sh lint       SwiftFormat and SwiftLint on Swift files changed since origin/main
#   scripts/check.sh format     let SwiftFormat fix those files
#   scripts/check.sh test       ShareCoreTests on macOS; extra arguments go to xcodebuild,
#                               e.g. scripts/check.sh test -only-testing:ShareCoreTests/BidiTextTests
#   scripts/check.sh build-ios  the TLingo app with its watch app and extensions, for the iOS Simulator
#
# CHECK_CACHE_DIR=<dir> keeps downloaded packages and compiled files there for the next run, as CI does.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

xcode() {
    ./ci_scripts/generate-app-secrets.sh
    local cache=()
    if [[ -n "${CHECK_CACHE_DIR:-}" ]]; then
        cache=(
            -clonedSourcePackagesDirPath "$CHECK_CACHE_DIR/packages"
            COMPILATION_CACHE_ENABLE_CACHING=YES
            COMPILATION_CACHE_CAS_PATH="$CHECK_CACHE_DIR/compiled"
        )
    fi
    # Nothing here reads the index, and every machine that runs this is Apple silicon.
    xcodebuild -project ios/AITranslator.xcodeproj -scheme TLingo -configuration Debug \
        -skipPackagePluginValidation -skipMacroValidation -showBuildTimingSummary \
        -onlyUsePackageVersionsFromResolvedFile \
        ${cache[@]+"${cache[@]}"} \
        CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO ARCHS=arm64 "$@"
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
    lint | format)
        files=()
        while IFS= read -r file; do files+=("$file"); done < <(changed_swift_files)
        if (( ${#files[@]} == 0 )); then
            echo "No Swift changes since origin/main."
            exit 0
        fi
        if [[ "$command" == format ]]; then
            swiftformat "${files[@]}"
            exit 0
        fi
        status=0
        swiftformat --lint "${files[@]}" || status=$?
        if command -v swiftlint > /dev/null; then
            swiftlint lint --strict "${files[@]}" || status=$?
        else
            # GitHub's Mac images come without it.
            echo "SwiftLint is not installed; skipped."
        fi
        exit "$status"
        ;;
    test)
        # xcodebuild runs the union of its filters, so the whole target only counts when no filter is given.
        [[ "$*" == *-only-testing:* ]] || set -- -only-testing:ShareCoreTests "$@"
        xcode -destination 'platform=macOS,arch=arm64' test "$@"
        ;;
    build-ios)
        xcode -destination 'generic/platform=iOS Simulator' build "$@"
        ;;
    *)
        sed -n '3,12p' "$0" >&2
        exit 64
        ;;
esac
