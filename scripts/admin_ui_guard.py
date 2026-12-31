#!/usr/bin/env python3
"""Reject new staff color literals and duplicated visual button recipes.

Existing stage-1 debt is outside this diff gate. A specialized control needs
an adjacent `admin-ui-guard: specialized <reason>` comment in the same file.
"""

import argparse
import json
import re
import subprocess
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
COLOR = re.compile(r"#[0-9a-fA-F]{3,8}\b|\b(?:rgb|hsl|oklch)a?\(")
GHOST = re.compile(r"staff-button-ghost")
RECIPE = re.compile(r"\bclass\s*=.{0,240}staff-button-(?:primary|outline|danger|ghost)")
VARIANT = re.compile(r"staff-button-(?:primary|outline|danger|ghost)")
EXPLAIN = re.compile(r"admin-ui-guard: specialized\s+\S.{7,}")
BASELINE = ROOT / "docs/admin/ui-legacy-baseline.json"


def in_scope(path):
    return (
        path.startswith(("lib/delivest_web/live/staff/", "lib/delivest_web/components/staff/"))
        or path == "lib/delivest_web/components/core_components.ex"
        or path in {
            "lib/delivest_web/components/layouts.ex",
            "lib/delivest_web/components/layouts/staff_app.html.heex",
        }
        or (path.startswith("assets/css/staff") and path.endswith(".css"))
    ) and path.endswith((".ex", ".heex", ".css"))


def problem(line):
    if COLOR.search(line) and not re.search(r"href=|\~p\"|#[{]", line):
        return "local color"
    if GHOST.search(line):
        return "ghost button"
    if RECIPE.search(line):
        return "manual button recipe"
    return None


def scan(diff):
    issues = []
    path = None
    recent_added = []
    class_context = False
    for line in diff.splitlines():
        if line.startswith("+++ b/"):
            path = line[6:]
            recent_added = []
            class_context = False
        elif line.startswith("+") and not line.startswith("+++"):
            value = line[1:]
            if path and in_scope(path):
                reason = problem(value)
                if class_context and VARIANT.search(value):
                    reason = reason or "manual button recipe"
                explained = any(EXPLAIN.search(item) for item in recent_added[-8:])
                if reason and not explained and not EXPLAIN.search(value):
                    issues.append(f"{path}: {reason}: {value.strip()}")
            if re.search(r"\bclass\s*=\s*\{\[", value):
                class_context = True
            if "]}" in value:
                class_context = False
            recent_added.append(value)
        elif not line.startswith(("@@", "---")):
            recent_added = []
            class_context = False
    return issues


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", default="4bad4fa8")
    parser.add_argument("--selftest", action="store_true")
    args = parser.parse_args()
    if args.selftest:
        duplicate = "+++ b/lib/delivest_web/live/staff/example.ex\n+class=\"staff-button staff-button-ghost\""
        specialized = (
            "+++ b/lib/delivest_web/live/staff/example.ex\n"
            "+# admin-ui-guard: specialized native map control\n"
            "+class=\"staff-button staff-button-ghost\""
        )
        assert len(scan(duplicate)) == 1
        assert scan(specialized) == []
        assert len(scan("+++ b/lib/delivest_web/live/staff/x.ex\n+# admin-ui-guard: specialized\n+class=\"staff-button staff-button-primary\"")) == 1
        assert len(scan("+++ b/lib/delivest_web/live/staff/x.ex\n+class=\"staff-button staff-button-sm staff-button-primary\"")) == 1
        assert len(scan("+++ b/lib/delivest_web/live/staff/x.ex\n+class=\"staff-button-primary staff-button\"")) == 1
        assert len(scan("+++ b/lib/delivest_web/live/staff/x.ex\n+class={[\n+  \"staff-button staff-button-sm\",\n+  \"staff-button-primary\"\n+] }")) == 1
        layout = "+++ b/lib/delivest_web/components/layouts/staff_app.html.heex\n"
        assert len(scan(layout + '+<button class="staff-button staff-button-primary">Save</button>')) == 1
        assert len(scan(layout + '+style="color: #123abc"')) == 1
        assert scan(layout + '+<Core.button variant="primary">Save</Core.button>') == []
        assert not in_scope("lib/delivest_web/components/layouts/root.html.heex")
        print("admin-ui guard selftest passed")
        return
    baseline = json.loads(BASELINE.read_text())
    if baseline["base"] != args.base:
        raise SystemExit("Baseline base SHA does not match --base")
    result = subprocess.run(
        ["git", "diff", "--unified=0", args.base, "--", "lib/delivest_web", "assets/css"],
        cwd=ROOT,
        text=True,
        capture_output=True,
        check=True,
    )
    untracked = subprocess.run(
        ["git", "ls-files", "--others", "--exclude-standard"],
        cwd=ROOT, text=True, capture_output=True, check=True
    ).stdout.splitlines()
    new_files = "\n".join(
        "+++ b/" + path + "\n" + "\n".join("+" + line for line in (ROOT / path).read_text().splitlines())
        for path in untracked if in_scope(path)
    )
    issues = scan(result.stdout + "\n" + new_files)
    if issues:
        print("\n".join(issues))
        raise SystemExit(1)
    print("admin-ui guard passed")


if __name__ == "__main__":
    main()
