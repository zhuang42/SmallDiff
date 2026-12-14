"""Compare matched dictation results locally. Python 3.9+, no network or dependencies."""
import argparse
import json
import math
import re
import unicodedata
from pathlib import Path

CASES = Path(__file__).with_name("cases.jsonl")


def read(path):
    rows = {}
    for line in Path(path).read_text(encoding="utf-8-sig").splitlines():
        if not line.strip():
            continue
        row = json.loads(line)
        key = row["id"]
        if not isinstance(key, str) or not key or key in rows:
            raise ValueError(f"Invalid or duplicate id in {path}: {key!r}")
        rows[key] = row
    if not rows:
        raise ValueError(f"Empty file: {path}")
    return rows


def contains(text, term):
    term = unicodedata.normalize("NFC", term)
    start = r"(?<![A-Za-z0-9_])" if term[0].isascii() else ""
    end = r"(?![A-Za-z0-9_])" if term[-1].isascii() else ""
    return bool(re.search(start + re.escape(term) + end, text))


def tokens(text):
    norm = unicodedata.normalize("NFKC", text).casefold().replace("’", "'")
    return re.findall(r"[\u3400-\u9fff]|[a-z]+(?:'[a-z]+)*|[0-9]+", norm)


def distance(a, b):
    prev = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        row = [i]
        for j, y in enumerate(b, 1):
            row.append(min(prev[j]+1, row[-1]+1, prev[j-1]+(x != y)))
        prev = row
    return prev[-1]


def evaluate(cases, rows):
    if rows.keys() != cases.keys():
        raise ValueError(f"Mismatched IDs: {sorted(rows.keys() ^ cases.keys())}")
    hits = total = intrusions = negatives = lost = critical = noise = silent = 0
    edits = units = 0
    elapsed, issues, passed = [], {}, {}
    for key, case in cases.items():
        row = rows[key]
        text = unicodedata.normalize("NFC", row["text"]).strip()
        terms, avoid, protect = (case.get(k, []) for k in ("terms", "avoid", "protect"))
        missing = [w for w in terms if not contains(text, w)]
        extra = [w for w in avoid if contains(text, w)]
        dropped = [w for w in protect if not contains(text, w)]
        quiet = case.get("silent", False)
        hits += len(terms) - len(missing)
        total += len(terms)
        negatives += bool(avoid)
        intrusions += bool(extra)
        critical += bool(protect)
        lost += bool(dropped)
        unexpected = bool(text) and quiet
        silent += quiet
        noise += unexpected
        flags = {"missing": missing, "intrusions": extra, "lost": dropped,
                 "unexpected_output": unexpected, "empty": not text and not quiet}
        flags = {k: v for k, v in flags.items() if v}
        if flags:
            issues[key] = flags
        if terms or avoid or protect or quiet:
            passed[key] = not flags
        if not quiet and not case.get("ambiguous"):
            ref = tokens(case["reference"])
            edits += distance(ref, tokens(text))
            units += len(ref)
        ms = row.get("ms")
        if ms is not None:
            if type(ms) not in (int, float) or not math.isfinite(ms) or ms < 0:
                raise ValueError(f"Invalid ms at {key}")
            if not quiet:
                elapsed.append(ms)
    elapsed.sort()

    def quantile(q):
        return elapsed[math.ceil(q * len(elapsed)) - 1] if elapsed else None

    return {"terms_hit": [hits, total], "cases_with_intrusion": [intrusions, negatives],
            "cases_missing_protected_text": [lost, critical], "noise_with_output": [noise, silent],
            "mixed_edits_and_units": [edits, units],
            "mer": round(edits / units, 6) if units else None,
            "latency_n": len(elapsed), "p50_ms": quantile(.50), "p95_ms": quantile(.95),
            "issues": issues}, passed


def compare(baseline, candidate):
    if baseline.keys() != candidate.keys():
        raise ValueError("Different rule sets")
    fixed = [k for k in baseline if candidate[k] and not baseline[k]]
    broken = [k for k in baseline if not candidate[k] and baseline[k]]
    return {"fixed_checks": fixed, "broken_checks": broken, "net": len(fixed)-len(broken)}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("results", nargs="+")
    p.add_argument("--cases", default=CASES)
    args = p.parse_args()
    cases = read(args.cases)
    baseline = None
    output = []
    for path in args.results:
        report, passed = evaluate(cases, read(path))
        report["file"] = Path(path).name
        if baseline is None:
            baseline = passed
        else:
            report["vs_first"] = compare(baseline, passed)
        output.append(report)
    print(json.dumps(output, indent=2, ensure_ascii=False))


if __name__ == "__main__":
    main()
