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
# CHECK_CACHE_DIR=<dir> keeps packages and build products there for the next run, as CI does.
# CHECK_LOG_DIR=<dir> writes the full output of xcodebuild there and prints only the lines that matter.

set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

xcode() {
    ./ci_scripts/generate-app-secrets.sh
    local arguments=(
        -project ios/AITranslator.xcodeproj -scheme TLingo -configuration Debug
        -skipPackagePluginValidation -skipMacroValidation -showBuildTimingSummary
        -onlyUsePackageVersionsFromResolvedFile
        # Nothing here reads the index or debugs the product, and every machine that runs this is Apple silicon.
        CODE_SIGNING_ALLOWED=NO COMPILER_INDEX_STORE_ENABLE=NO GCC_GENERATE_DEBUGGING_SYMBOLS=NO ARCHS=arm64
    )
    if [[ -n "${CHECK_CACHE_DIR:-}" ]]; then
        arguments+=(
            -derivedDataPath "$CHECK_CACHE_DIR/DerivedData"
            # Remembers parsed package manifests; the packages themselves are in DerivedData.
            -packageCachePath "$CHECK_CACHE_DIR/package-cache" -disablePackageRepositoryCache
        )
    fi
    if [[ -z "${CHECK_LOG_DIR:-}" ]]; then
        xcodebuild "${arguments[@]}" "$@"
        return
    fi

    local log="$CHECK_LOG_DIR/$command.log" status
    mkdir -p "$CHECK_LOG_DIR"
    set +e
    xcodebuild "${arguments[@]}" "$@" 2>&1 | tee "$log" | grep --line-buffered -E \
        "error:|TLingo/ios/.*warning:|✘|\*\* |Test run|^(Resolve Package Graph|Resolved source packages|CreateBuildDescription|Testing started)"
    status="${PIPESTATUS[0]}"
    set -e
    if (( status != 0 )); then
        echo "Each error with its context:"
        grep -n -A8 -E "error:|✘" "$log" | head -400 || true
    fi
    sed -n '/Build Timing Summary/,/^\*\* /p' "$log"
    echo "Swift compile tasks: $(grep -c '^SwiftCompile ' "$log" || true)"
    return "$status"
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
        # Collecting system diagnostics after a failed test takes longer than the tests.
        xcode -destination 'platform=macOS,arch=arm64' -collect-test-diagnostics never test "$@"
        ;;
    build-ios)
        xcode -destination 'generic/platform=iOS Simulator' build "$@"
        ;;
    *)
        sed -n '3,12p' "$0" >&2
        exit 64
        ;;
esac
