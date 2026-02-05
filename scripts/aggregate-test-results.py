#!/usr/bin/env python3
"""
aggregate-test-results.py — Combine TAP results into a JSON report.

Usage:
    python3 scripts/aggregate-test-results.py <results-dir> [--output report.json]

Reads all .tap files from <results-dir> (recursively) and produces a single
JSON report suitable for CI artifact upload and status reporting.

Output format:
{
    "timestamp": "2026-02-04T12:00:00Z",
    "total": 42,
    "passed": 40,
    "failed": 1,
    "skipped": 1,
    "suites": [
        {
            "name": "boot-1024mb",
            "file": "boot-1024mb.tap",
            "total": 10,
            "passed": 10,
            "failed": 0,
            "skipped": 0,
            "tests": [...]
        }
    ],
    "failures": [
        {"suite": "userland", "name": "grep functional", "reason": "..."}
    ]
}
"""

import json
import os
import re
import sys
from datetime import datetime, timezone
from pathlib import Path


def parse_tap_file(filepath: Path) -> dict:
    """Parse a TAP v13 file and return structured results."""
    suite_name = filepath.stem
    tests = []
    current_test = None

    with open(filepath, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.rstrip("\n")

            # TAP version header
            if line.startswith("TAP version"):
                continue

            # Plan line: 1..N
            plan_match = re.match(r"^1\.\.(\d+)", line)
            if plan_match:
                continue

            # ok N - description
            ok_match = re.match(
                r"^(ok|not ok)\s+(\d+)\s*-?\s*(.*)", line
            )
            if ok_match:
                status_str = ok_match.group(1)
                num = int(ok_match.group(2))
                desc = ok_match.group(3).strip()

                # Check for SKIP
                skip_match = re.search(r"#\s*SKIP\s*(.*)", desc)
                if skip_match:
                    status = "skip"
                    skip_reason = skip_match.group(1).strip()
                    desc = re.sub(r"\s*#\s*SKIP.*", "", desc)
                else:
                    status = "pass" if status_str == "ok" else "fail"
                    skip_reason = None

                current_test = {
                    "number": num,
                    "description": desc,
                    "status": status,
                    "reason": skip_reason or "",
                }
                tests.append(current_test)
                continue

            # YAML block reason (after not ok)
            if current_test and current_test["status"] == "fail":
                reason_match = re.match(r"^\s+reason:\s*(.*)", line)
                if reason_match:
                    current_test["reason"] = reason_match.group(1).strip()

            # Diagnostic line
            if line.startswith("#"):
                continue

    passed = sum(1 for t in tests if t["status"] == "pass")
    failed = sum(1 for t in tests if t["status"] == "fail")
    skipped = sum(1 for t in tests if t["status"] == "skip")

    return {
        "name": suite_name,
        "file": filepath.name,
        "total": len(tests),
        "passed": passed,
        "failed": failed,
        "skipped": skipped,
        "tests": tests,
    }


def find_tap_files(directory: Path) -> list[Path]:
    """Recursively find all .tap files."""
    return sorted(directory.rglob("*.tap"))


def aggregate(results_dir: Path) -> dict:
    """Aggregate all TAP files into a single report."""
    tap_files = find_tap_files(results_dir)

    if not tap_files:
        return {
            "timestamp": datetime.now(timezone.utc).isoformat(),
            "total": 0,
            "passed": 0,
            "failed": 0,
            "skipped": 0,
            "suites": [],
            "failures": [],
            "error": f"No .tap files found in {results_dir}",
        }

    suites = []
    all_failures = []

    for tap_file in tap_files:
        suite = parse_tap_file(tap_file)
        suites.append(suite)

        for test in suite["tests"]:
            if test["status"] == "fail":
                all_failures.append({
                    "suite": suite["name"],
                    "name": test["description"],
                    "reason": test.get("reason", ""),
                })

    total = sum(s["total"] for s in suites)
    passed = sum(s["passed"] for s in suites)
    failed = sum(s["failed"] for s in suites)
    skipped = sum(s["skipped"] for s in suites)

    return {
        "timestamp": datetime.now(timezone.utc).isoformat(),
        "total": total,
        "passed": passed,
        "failed": failed,
        "skipped": skipped,
        "suites": suites,
        "failures": all_failures,
    }


def main():
    if len(sys.argv) < 2:
        print(f"Usage: {sys.argv[0]} <results-dir> [--output report.json]", file=sys.stderr)
        sys.exit(1)

    results_dir = Path(sys.argv[1])
    output_file = None

    if "--output" in sys.argv:
        idx = sys.argv.index("--output")
        if idx + 1 < len(sys.argv):
            output_file = sys.argv[idx + 1]

    if not results_dir.exists():
        print(f"ERROR: Directory not found: {results_dir}", file=sys.stderr)
        sys.exit(1)

    report = aggregate(results_dir)

    report_json = json.dumps(report, indent=2)

    if output_file:
        with open(output_file, "w") as f:
            f.write(report_json)
        print(f"Report written to {output_file}", file=sys.stderr)
    else:
        print(report_json)

    # Exit with failure if any tests failed
    if report["failed"] > 0:
        print(
            f"\n❌ {report['failed']}/{report['total']} tests failed",
            file=sys.stderr,
        )
        sys.exit(1)
    else:
        print(
            f"\n✅ {report['passed']}/{report['total']} tests passed "
            f"({report['skipped']} skipped)",
            file=sys.stderr,
        )
        sys.exit(0)


if __name__ == "__main__":
    main()
