#!/usr/bin/env python3
"""Mechanically enforce repository invariants, boundaries, release metadata, and lints."""

from __future__ import annotations

import json
import os
import plistlib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PBXPROJ = ROOT / "ios/AITranslator.xcodeproj/project.pbxproj"


def run(cmd: list[str], cwd: Path = ROOT) -> subprocess.CompletedProcess[str]:
    return subprocess.run(cmd, cwd=cwd, text=True, capture_output=True)


def check_no_tracked_secrets_or_backups(errors: list[str]) -> None:
    tracked = run(["git", "ls-files"]).stdout.splitlines()
    for rel in tracked:
        if rel.endswith("AppSecrets.swift"):
            errors.append(f"Generated AppSecrets.swift must never be tracked: {rel}")
        if ".xcstrings.bak" in rel:
            errors.append(f"Backup xcstrings file must not be tracked: {rel}")

    for path in (ROOT / "ios").rglob("*.xcstrings.bak*"):
        rel = path.relative_to(ROOT)
        errors.append(f"Remove .xcstrings.bak* file from ios/ (PBXFileSystemSynchronizedRootGroup bundles it): {rel}")


def check_json_files(errors: list[str]) -> None:
    patterns = ("*.xcstrings", "ReleaseNotes.json", "DefaultConfiguration.json", "design-system/*.json")
    seen: set[Path] = set()
    for pattern in patterns:
        for path in ROOT.rglob(pattern) if "/" not in pattern else ROOT.glob(pattern):
            if ".claude/worktrees" in str(path) or ".airbuild" in str(path) or ".build" in str(path):
                continue
            if path in seen or not path.is_file():
                continue
            seen.add(path)
            try:
                json.loads(path.read_text(encoding="utf-8"))
            except Exception as exc:
                errors.append(f"Invalid JSON in {path.relative_to(ROOT)}: {exc}")


def check_release_notes(errors: list[str]) -> None:
    res = run([sys.executable, str(ROOT / "scripts/release_notes.py"), "--check"])
    if res.returncode != 0:
        errors.append(f"release_notes.py --check failed:\n{res.stderr.strip() or res.stdout.strip()}")


def check_marketing_versions(errors: list[str]) -> None:
    if not PBXPROJ.exists():
        errors.append("Missing ios/AITranslator.xcodeproj/project.pbxproj")
        return
    text = PBXPROJ.read_text(encoding="utf-8")
    versions = set(re.findall(r"MARKETING_VERSION = ([0-9.]+);", text))
    app_versions = versions - {"1.0.0"}  # TLingoHelper keeps 1.0.0
    if len(app_versions) != 1:
        errors.append(f"Expected exactly 1 shared app MARKETING_VERSION in pbxproj, found: {sorted(app_versions)}")


def check_module_boundaries(errors: list[str]) -> None:
    for path in (ROOT / "ios/ShareCore").rglob("*.swift"):
        content = path.read_text(encoding="utf-8")
        if re.search(r"^\s*import\s+AITranslator\b", content, re.MULTILINE):
            errors.append(f"ShareCore must not import AITranslator: {path.relative_to(ROOT)}")

    for path in (ROOT / "ios/TLingoHelper").rglob("*.swift"):
        content = path.read_text(encoding="utf-8")
        if re.search(r"^\s*import\s+(ShareCore|StoreKit|AITranslator)\b", content, re.MULTILINE):
            errors.append(f"TLingoHelper must not import ShareCore/StoreKit/AITranslator: {path.relative_to(ROOT)}")

    pbx = PBXPROJ.read_text(encoding="utf-8")
    # Verify TLingoHelper and TLingoWidgets target blocks do not link ShareCore.framework
    for target_name in ("TLingoHelper", "TLingoWidgets"):
        m = re.search(
            rf"/\* {target_name} \*/ = \{{.*?isa = PBXNativeTarget;.*?frameworks = \((.*?)\);",
            pbx,
            re.DOTALL,
        )
        if m and "ShareCore.framework" in m.group(1):
            errors.append(f"{target_name} target must not link ShareCore.framework")

    # Verify AirFeedback remains isolated to ios/AITranslator
    airfeedback_tokens = ("AirCrashReports", "AirDeviceProof", "AirFeedbackConfiguration")
    for folder in ("ios/ShareCore", "ios/TLingoHelper", "ios/TLingoWidgets", "ios/TranslationUI", "ios/TLingoBroadcastUpload"):
        root_dir = ROOT / folder
        if not root_dir.exists():
            continue
        for path in root_dir.rglob("*.swift"):
            content = path.read_text(encoding="utf-8")
            for token in airfeedback_tokens:
                if token in content:
                    errors.append(f"AirFeedback symbol '{token}' must stay isolated to ios/AITranslator: {path.relative_to(ROOT)}")


def check_retired_symbols(errors: list[str]) -> None:
    retired = ("azureGPTRealtimeTranslator", "gpt-realtime-translate", "Azure GPT Realtime")
    for path in (ROOT / "ios").rglob("*.swift"):
        content = path.read_text(encoding="utf-8")
        for token in retired:
            if token in content:
                errors.append(f"Retired Azure symbol '{token}' found in {path.relative_to(ROOT)}")


def check_perf_invariants(errors: list[str]) -> None:
    llm_service = ROOT / "ios/ShareCore/Networking/LLMService.swift"
    if llm_service.exists():
        text = llm_service.read_text(encoding="utf-8")
        m = re.search(r"private func sendModelRequest\(.*?\n    private func ", text, re.DOTALL)
        body = m.group(0) if m else text
        if "UsageSubjectProvider.current(" in body:
            errors.append("LLMService.sendModelRequest must not call UsageSubjectProvider.current() (per-model @MainActor hop)")

    home_vm = ROOT / "ios/ShareCore/UI/Home/HomeViewModel.swift"
    if home_vm.exists():
        text = home_vm.read_text(encoding="utf-8")
        idx = text.find("WordLookupDetector.isWordOrPhrase")
        if idx != -1:
            ctx = text[max(0, idx - 200) : idx + 80]
            if "BuiltInActionCatalog.translateActionID" not in ctx:
                errors.append("HomeViewModel WordLookupDetector fallback must stay scoped to BuiltInActionCatalog.translateActionID")

    for rel in (
        "ios/ShareCore/UI/Home/HomeView+InputAndChrome.swift",
        "ios/AITranslator/UI/SidebarLayoutView.swift",
    ):
        p = ROOT / rel
        if not p.exists():
            continue
        text = p.read_text(encoding="utf-8")
        idx = text.find(".translationRecordSaved")
        if idx != -1:
            window = text[idx : idx + 350]
            if "Task.sleep" not in window:
                errors.append(f"Expected Task.sleep debounce for .translationRecordSaved listener in {rel}")


def check_privacy_manifests(errors: list[str]) -> None:
    app_plist_path = ROOT / "ios/AITranslator/PrivacyInfo.xcprivacy"
    if app_plist_path.exists():
        app_plist = plistlib.loads(app_plist_path.read_bytes())
        collected = {entry.get("NSPrivacyCollectedDataType"): entry for entry in app_plist.get("NSPrivacyCollectedDataTypes", [])}
        expected_types = {
            "NSPrivacyCollectedDataTypeCustomerSupport",
            "NSPrivacyCollectedDataTypePhotosorVideos",
            "NSPrivacyCollectedDataTypeCrashData",
        }
        missing = expected_types - set(collected.keys())
        if missing:
            errors.append(f"ios/AITranslator/PrivacyInfo.xcprivacy missing collected data types: {sorted(missing)}")
        for dtype, entry in collected.items():
            if entry.get("NSPrivacyCollectedDataTypeLinked") is not False or entry.get("NSPrivacyCollectedDataTypeTracking") is not False:
                errors.append(f"{dtype} in AITranslator PrivacyInfo.xcprivacy must set Linked=false and Tracking=false")

    expected_api_reasons = {
        "ios/AITranslator/PrivacyInfo.xcprivacy": {"NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1"}},
        "ios/ShareCore/PrivacyInfo.xcprivacy": {
            "NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1"},
            "NSPrivacyAccessedAPICategoryFileTimestamp": {"C617.1"},
            "NSPrivacyAccessedAPICategorySystemBootTime": {"35F9.1"},
        },
        "ios/TLingoBroadcastUpload/PrivacyInfo.xcprivacy": {"NSPrivacyAccessedAPICategoryUserDefaults": {"CA92.1", "1C8F.1"}},
    }
    for rel, req in expected_api_reasons.items():
        p = ROOT / rel
        if not p.exists():
            errors.append(f"Missing privacy manifest: {rel}")
            continue
        plist = plistlib.loads(p.read_bytes())
        apis = {e.get("NSPrivacyAccessedAPIType"): set(e.get("NSPrivacyAccessedAPITypeReasons", [])) for e in plist.get("NSPrivacyAccessedAPITypes", [])}
        for api_type, reasons in req.items():
            if not reasons.issubset(apis.get(api_type, set())):
                errors.append(f"{rel} missing {api_type} reasons {sorted(reasons - apis.get(api_type, set()))}")


def check_shell_scripts(errors: list[str]) -> None:
    for script in list((ROOT / "ci_scripts").glob("*.sh")) + list((ROOT / "ios/ci_scripts").glob("*.sh")):
        res = run(["bash", "-n", str(script)])
        if res.returncode != 0:
            errors.append(f"bash -n failed for {script.relative_to(ROOT)}: {res.stderr.strip()}")


def check_markdown_links_and_schemes(errors: list[str]) -> None:
    link_re = re.compile(r"\[[^\]]+\]\(([^)#]+)(?:#[^)]+)?\)")
    for md in run(["git", "ls-files", "*.md"]).stdout.splitlines():
        md_path = ROOT / md
        if not md_path.exists():
            continue
        text = md_path.read_text(encoding="utf-8")
        # Strip fenced code blocks before checking links
        stripped = re.sub(r"```.*?```", "", text, flags=re.DOTALL)
        for match in link_re.finditer(stripped):
            target = match.group(1).strip()
            if not target or "://" in target or target.startswith("mailto:") or "<" in target:
                continue
            resolved = (md_path.parent / target).resolve()
            if not resolved.exists():
                errors.append(f"Broken relative link in {md}: '{target}'")

    schemes_dir = ROOT / "ios/AITranslator.xcodeproj/xcshareddata/xcschemes"
    available_schemes = {p.stem for p in schemes_dir.glob("*.xcscheme")}
    for expected in ("TLingo", "TLingoHelper", "TLingoTranslation", "TLingoUITests"):
        if expected not in available_schemes:
            errors.append(f"Expected Xcode scheme missing: {expected}")


def main() -> int:
    errors: list[str] = []
    check_no_tracked_secrets_or_backups(errors)
    check_json_files(errors)
    check_release_notes(errors)
    check_marketing_versions(errors)
    check_module_boundaries(errors)
    check_retired_symbols(errors)
    check_perf_invariants(errors)
    check_privacy_manifests(errors)
    check_shell_scripts(errors)
    check_markdown_links_and_schemes(errors)

    if errors:
        print("❌ Repository verification failed:", file=sys.stderr)
        for err in errors:
            print(f"  - {err}", file=sys.stderr)
        return 1

    print("✅ All repository checks passed.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
