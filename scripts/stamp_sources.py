#!/usr/bin/env python3
"""Give every source file a modification time that follows from its content.

A fresh checkout dates all files "now", and Xcode would compile everything again even though the build products of the
last run were restored. With these dates it sees only the files whose content changed. Meant for CI checkouts.
"""

import os
import subprocess

GENERATED = ["ios/ShareCore/Configuration/AppSecrets.swift"]


def git(*arguments: str) -> str:
    return subprocess.check_output(["git", *arguments], text=True)


def stamp(path: str, object_id: str) -> None:
    # A date between 2001 and 2010: always older than any build product.
    seconds = 1_000_000_000 + int(object_id[:7], 16)
    os.utime(path, (seconds, seconds), follow_symlinks=False)


def main() -> None:
    # Trees come with -t: Xcode also looks at the dates of folders, whose ID covers all names below them.
    entries = [entry.split("\t") for entry in git("ls-tree", "-r", "-t", "-z", "HEAD", "ios/").split("\0") if entry]
    # Children first, because changing a file's date can touch its folder.
    for details, path in sorted(entries, key=lambda entry: entry[1].count("/"), reverse=True):
        stamp(path, details.split()[2])
    for path in GENERATED:
        if os.path.exists(path):
            stamp(path, git("hash-object", path))


if __name__ == "__main__":
    main()
