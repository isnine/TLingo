#!/usr/bin/env python3
"""Build Apple-hosted Background Assets packs for on-device models.

Files are cloned (APFS) into `<output>/sources` first, so the models must be on the same volume to avoid a full copy.
Keep pack IDs and directories in sync with
ios/ShareCore/Realtime/Recognition/RecognitionAssetPack.swift, and file lists with
FluidAudio's ModelNames.CohereTranscribe.requiredModelsWithWordTimestamps and
ModelNames.OfflineDiarizer.requiredModels. The diarizer revision marker must equal
Repo.diarizer.revision of the FluidAudio version in use, or FluidAudio tries to re-download.

Usage:
    scripts/build_asset_packs.py [--output build/asset-packs] [--pack cohere|diarizer] \\
        --cohere-dir <.../cohere-transcribe-2.0-nano/q8> --diarizer-dir <.../speaker-diarization>

Then upload each .aar with `asc background-assets` (or Transporter). Test locally with
`xcrun ba-serve --host <host> build/asset-packs/*.aar` and a Background Assets URL override.
"""

import argparse
import json
import shutil
import subprocess
import sys
from pathlib import Path

PACKS = {
    "cohere": (
        "CohereTranscribe2Nano",
        "cohere-transcribe-2.0-nano/q8",
        [
            "cohere_encoder_v3.mlmodelc",
            "cohere_decoder_cache_external_v4.mlmodelc",
            "cohere_alignment_head.mlmodelc",
            "vocab.json",
            "alignment_tokenizer.json",
        ],
    ),
    "diarizer": (
        "SpeakerDiarization",
        "speaker-diarization",
        [
            "Segmentation.mlmodelc",
            "FBank.mlmodelc",
            "Embedding.mlmodelc",
            "PldaRho.mlmodelc",
            "plda-parameters.json",
            ".fluidaudio-revision",
        ],
    ),
}


def build(name: str, source: Path, output: Path) -> Path:
    pack_id, directory, paths = PACKS[name]
    missing = [path for path in paths if not (source / path).exists()]
    if missing:
        raise SystemExit(f"{source} is missing {', '.join(missing)}")

    source_root = output / "sources" / pack_id
    shutil.rmtree(source_root, ignore_errors=True)
    (source_root / directory).mkdir(parents=True)
    selectors = []
    for path in paths:
        destination = f"{directory}/{path}"
        subprocess.run(["cp", "-cR", str(source / path), str(source_root / destination)], check=True)
        kind = "directory" if (source / path).is_dir() else "file"
        selectors.append({kind: destination})
    manifest = {
        "assetPackID": pack_id,
        "downloadPolicy": {"onDemand": {}},
        "fileSelectors": selectors,
        "platforms": ["iOS", "macOS"],
    }
    (source_root / "Manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    archive = (output / f"{pack_id}.aar").resolve()
    subprocess.run(
        ["xcrun", "ba-package", "package", "Manifest.json", "--output-path", str(archive)],
        cwd=source_root,
        check=True,
    )
    print(f"built {archive} ({archive.stat().st_size / 1_048_576:.1f} MiB)")
    return archive


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--output", type=Path, default=Path("build/asset-packs"))
    parser.add_argument("--pack", choices=sorted(PACKS), action="append")
    parser.add_argument("--cohere-dir", type=Path)
    parser.add_argument("--diarizer-dir", type=Path)
    args = parser.parse_args()
    sources = {"cohere": args.cohere_dir, "diarizer": args.diarizer_dir}
    for name in args.pack or sorted(PACKS):
        if sources[name] is None:
            parser.error(f"--{name}-dir is required to build the {name} pack")
        build(name, sources[name], args.output)
    return 0


if __name__ == "__main__":
    sys.exit(main())
