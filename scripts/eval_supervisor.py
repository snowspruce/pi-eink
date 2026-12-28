#!/usr/bin/env python3
"""Deterministic golden-case evaluator for supervisor reports.

Checks schema/evidence allowlist plus lightweight business-rule terms; a real LLM
report can be dropped into a case's `report` for manual/local quality review. Exits
0 only when all 15 cases pass. No network/LLM calls.
"""
import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "viewer"))
import supervisor  # noqa: E402

DEFAULT_CASES = ROOT / "scripts" / "eval" / "supervisor" / "cases.json"


def evaluate(path):
    data = json.loads(Path(path).read_text(encoding="utf-8"))
    cases = data.get("cases") if isinstance(data, dict) else None
    if not isinstance(cases, list) or not cases:
        raise SystemExit("cases file must contain a non-empty cases list")
    results = []
    for case in cases:
        name = str(case.get("name") or "unnamed")
        report = case.get("report")
        snapshot = case.get("snapshot") if isinstance(case.get("snapshot"), dict) else {}
        ok, error = supervisor.validate_report(report, snapshot)
        expect_valid = bool(case.get("expect_valid", True))
        passed = ok == expect_valid
        if passed and ok and expect_valid:
            text = json.dumps(report, ensure_ascii=False)
            for term in case.get("required_terms") or []:
                if term and term not in text:
                    passed = False
                    error = "missing required term: %s" % term
                    break
            for term in case.get("forbidden_terms") or []:
                if term and term in text:
                    passed = False
                    error = "forbidden term: %s" % term
                    break
        elif passed and not expect_valid:
            error = None
        elif not passed and error is None:
            error = "expected invalid report" if expect_valid else "expected valid report"
        results.append({"name": name, "ok": passed, "error": error or ""})
    return results


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--cases", default=str(DEFAULT_CASES))
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--update-baseline", action="store_true")
    args = parser.parse_args()
    results = evaluate(args.cases)
    passed = sum(1 for item in results if item["ok"])
    if args.json:
        print(json.dumps({"total": len(results), "passed": passed,
                          "failed": len(results) - passed, "results": results},
                         ensure_ascii=False, indent=2))
    else:
        for item in results:
            print("%s %s%s" % ("PASS" if item["ok"] else "FAIL", item["name"],
                               (" — " + item["error"]) if item["error"] else ""))
        print("EVAL %d/%d passed" % (passed, len(results)))
    if args.update_baseline:
        Path(args.cases).with_name("baseline.json").write_text(
            json.dumps({"total": len(results), "passed": passed,
                        "cases": [item["name"] for item in results if item["ok"]]},
                       ensure_ascii=False, indent=2) + "\n")
    return 0 if passed == len(results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
