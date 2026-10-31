#!/usr/bin/env python3
"""全件クエリの測定用に、外部データを使わない狭い合成 CSV を作る。"""
from __future__ import annotations

import argparse
import csv
import hashlib
import json
from pathlib import Path

HEADER = ["id", "amount", "category", "enabled", "note", "event_at"]
CATEGORIES = ("desktop", "service", "worker", "browser")


def generate(path: Path, rows: int) -> dict:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("w", encoding="utf-8", newline="") as output:
        writer = csv.writer(output, lineterminator="\r\n")
        writer.writerow(HEADER)
        for index in range(rows):
            # 大小が交互に現れる数値と同値を含め、単純な逆順だけを測らない。
            note = 'sample\nquoted "value"' if index % 97 == 0 else "regular note"
            writer.writerow([
                index, (index * 7919) % 100_000, CATEGORIES[index % 4],
                str(index % 7 == 0).lower(), note, "2026-10-31T08:00:00Z",
            ])
    digest = hashlib.sha256()
    with path.open("rb") as source:
        for chunk in iter(lambda: source.read(1024 * 1024), b""):
            digest.update(chunk)
    return {
        "fixture": "fully synthetic; no imported records",
        "data_rows": rows, "columns": len(HEADER), "bytes": path.stat().st_size,
        "sha256": digest.hexdigest(),
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", nargs="?", type=Path, default=Path("sample/large/query-synthetic.csv"))
    parser.add_argument("--rows", type=int, default=1_000_000)
    args = parser.parse_args()
    if args.rows < 0:
        parser.error("--rows must be nonnegative")
    print(json.dumps(generate(args.output, args.rows), sort_keys=True))


if __name__ == "__main__":
    main()
