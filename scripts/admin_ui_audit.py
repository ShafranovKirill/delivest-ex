#!/usr/bin/env python3
"""Recount the eight literal stage-1 staff LiveView patterns.

Run from any directory: python3 server/scripts/admin_ui_audit.py --write
The historical audit is a textual census, not a component usage analysis.
"""

import argparse
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
LIVE = ROOT / "lib/delivest_web/live/staff"
PATTERNS = {
    "button_class": r"staff-button-(?:ghost|primary|outline|danger)\b",
    "input": r"<\.input\b",
    "section": r"<\.form_section\b",
    "actions": r"<\.(?:editor_actions|form_actions)\b",
    "table": r"<\.(?:data_table|table)\b",
    "html_button": r"<button\b",
    "form": r"<\.form\b",
    "error_summary": r"<\.error_summary\b",
}
BASELINE = dict(zip(PATTERNS, (445, 343, 28, 3, 81, 369, 79, 14)))
COLOR = re.compile(r"#[0-9a-fA-F]{3,8}\b|\b(?:rgb|hsl|oklch)a?\(")


def census():
    files = sorted((*LIVE.rglob("*.ex"), *LIVE.rglob("*.heex")))
    compiled = {name: re.compile(pattern) for name, pattern in PATTERNS.items()}
    rows = {}
    for path in files:
        value = path.read_text()
        counts = {name: len(pattern.findall(value)) for name, pattern in compiled.items()}
        rows[str(path.relative_to(ROOT))] = counts
    colors = {}
    for path in sorted((ROOT / "assets/css").glob("staff*.css")):
        colors[str(path.relative_to(ROOT))] = len(COLOR.findall(path.read_text()))
    return {
        "scope": "lib/delivest_web/live/staff/**/*.{ex,heex}",
        "patterns": PATTERNS,
        "baseline": BASELINE,
        "files_scanned": len(files),
        "totals": {key: sum(row[key] for row in rows.values()) for key in PATTERNS},
        "files_with_matches": {
            key: sum(row[key] > 0 for row in rows.values()) for key in PATTERNS
        },
        "css_color_literals": colors,
        "files": rows,
    }


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", action="store_true")
    parser.add_argument("--check", action="store_true")
    args = parser.parse_args()
    result = census()
    target = ROOT / "docs/admin/stage-10/audit.json"
    content = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
    if args.check:
        if not target.exists() or target.read_text() != content:
            raise SystemExit("admin-ui audit snapshot is stale; run --write")
        print("admin-ui audit snapshot matches")
    elif args.write:
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(content)
        print(target)
    else:
        print(json.dumps({key: result[key] for key in ("files_scanned", "baseline", "totals", "files_with_matches", "css_color_literals")}, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
