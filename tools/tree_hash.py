#!/usr/bin/env python3
"""Print the tree hash of a folder, the same algorithm the export tool uses when it hashes an export.

  tree_hash.py DIR            the hash of DIR, file paths taken relative to DIR
  tree_hash.py --set DIR...   the hash of the named folders together, paths taken relative to the repository root
                              (the hash of the whole export: addons/gateri_replay and addons/gateri_replay_gdunit)
  tree_hash.py --check        compare every row of tools/tree-hashes.tsv with the folders on disk (exit 1 on a difference)

The hash is a sha256 over, for each file in sorted path order, `path NUL sha256(content) NEWLINE`. Standard library only.
"""
from __future__ import annotations

import hashlib
import os
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
PINS = ROOT / "tools" / "tree-hashes.tsv"


def files_of(tree: Path) -> list[str]:
    # A `.import` file is the editor's import record of an asset beside it (the workbench icons get one on the first import):
    # it is written in this project, not shipped in the export, so it is not part of the tree.
    return sorted(str(p.relative_to(tree)).replace(os.sep, "/") for p in tree.rglob("*") if p.is_file() and p.suffix != ".import")


def file_digests(tree: Path, prefix: str = "") -> dict[str, str]:
    return {prefix + rel: hashlib.sha256((tree / rel).read_bytes()).hexdigest() for rel in files_of(tree)}


def combine(digests: dict[str, str]) -> str:
    digest = hashlib.sha256()
    for rel in sorted(digests):
        digest.update(rel.encode() + b"\0" + digests[rel].encode() + b"\n")
    return digest.hexdigest()


def tree_hash(tree: Path) -> str:
    return combine(file_digests(tree))


def set_hash(folders: list[Path]) -> str:
    digests: dict[str, str] = {}
    for folder in folders:
        digests.update(file_digests(folder, str(folder.resolve().relative_to(ROOT)).replace(os.sep, "/") + "/"))
    return combine(digests)


def pins() -> list[tuple[str, str]]:
    rows = []
    for line in PINS.read_text(encoding="utf-8").splitlines():
        if line.strip() and not line.startswith("#"):
            folder, sha = line.split("\t")[:2]
            rows.append((folder, sha))
    return rows


def check() -> int:
    status = 0
    rows = pins()
    for folder, expected in rows:
        if folder == "SET":
            continue
        observed = tree_hash(ROOT / folder)
        print(f"tree-hash {'OK' if observed == expected else 'DIFFERS'} {folder} {observed}")
        status |= observed != expected
    for folder, expected in rows:
        if folder != "SET":
            continue
        names = [f for f, _ in rows if f != "SET"]
        observed = set_hash([ROOT / n for n in names])
        print(f"tree-hash {'OK' if observed == expected else 'DIFFERS'} export-set {observed}")
        status |= observed != expected
    return 1 if status else 0


def main() -> int:
    args = sys.argv[1:]
    if args == ["--check"]:
        return check()
    if args and args[0] == "--set" and len(args) > 1:
        print(set_hash([Path(a) for a in args[1:]]))
        return 0
    if len(args) == 1 and not args[0].startswith("--"):
        print(tree_hash(Path(args[0])))
        return 0
    print(__doc__, file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
