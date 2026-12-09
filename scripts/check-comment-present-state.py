#!/usr/bin/env python3
"""check-comment-present-state.py — comments in this repo's workflows and scripts
describe what the code IS, never the incident that produced it (D-CODE-4).

A comment line is scanned for three classes the present-state standard forbids in
authored guidance prose:

  incident     a measurement narrative ("MEASURED", "measured:")
  history      a history verb or a before/after frame ("stayed", "never ran",
               "used to", "previously", "no longer", "before the fix", "pre-fix")
  issue-reason an issue/PR number given as the reason (a comment line carrying
               `owner/repo#N`, or a bare `#NNN`, where the line also carries a
               causal word: because, since, reason, justifies)

Existing hits are BASELINED as a HIT COUNT PER FILE: a new hit beyond the
baseline count fails, and a baseline row the tree no longer matches fails too
(a baseline row counts down in the change that removes mentions; it is never
raised by hand). Generate or refresh the baseline with `--write-baseline` in the
change that removes mentions.

  scripts/check-comment-present-state.py [--root DIR] [--baseline FILE] [--write-baseline]
  scripts/check-comment-present-state.py --self-test

Exit 0 clean, 1 findings, 2 usage.
"""

import argparse
import json
import os
import re
import sys

CLASSES = {
    "incident": [r"\bMEASURED\b", r"\bmeasured:"],
    "history": [
        r"\bstayed\b",
        r"\bnever ran\b",
        r"\bnever happened\b",
        r"\bused to\b",
        r"\bpreviously\b",
        r"\bno longer\b",
        r"\bbefore the fix\b",
        r"\bpre-fix\b",
        r"\bpre-#\d",
    ],
}
ISSUE_REASON = re.compile(r"(?:[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#\d{2,}")
CAUSAL = re.compile(r"\b(because|since|reason|justif)", re.IGNORECASE)


def comment_text(path: str, line: str) -> str:
    s = line.strip()
    if s.startswith("#") and not s.startswith("#!"):
        return s
    if s.startswith("//"):
        return s
    return ""


def scan_file(root: str, rel: str):
    hits = []
    with open(os.path.join(root, rel), encoding="utf-8") as f:
        for n, line in enumerate(f, 1):
            body = comment_text(rel, line)
            if not body:
                continue
            for cls, pats in CLASSES.items():
                for pat in pats:
                    if re.search(pat, body):
                        hits.append({"file": rel, "line": n, "class": cls})
                        break
                else:
                    continue
                break
            else:
                if ISSUE_REASON.search(body) and CAUSAL.search(body):
                    hits.append({"file": rel, "line": n, "class": "issue-reason"})
    return hits


def paths(root: str):
    out = []
    wf = os.path.join(root, ".github", "workflows")
    if os.path.isdir(wf):
        for name in sorted(os.listdir(wf)):
            if name.endswith((".yml", ".yaml")):
                out.append(os.path.join(".github", "workflows", name))
    sd = os.path.join(root, "scripts")
    if os.path.isdir(sd):
        for name in sorted(os.listdir(sd)):
            if name.endswith((".sh", ".py")):
                out.append(os.path.join("scripts", name))
    return out


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--root", default=os.getcwd())
    ap.add_argument("--baseline", default=os.path.join("scripts", "comment-present-state-baseline.json"))
    ap.add_argument("--write-baseline", action="store_true")
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()

    if a.self_test:
        pre = "// MEASURED: PRs armed on a queue-enabled branch stayed OPEN for 30+ minutes"
        post = "// A MERGE-QUEUE BRANCH LANDS BY ENQUEUE: the step enqueues and verifies the entry."
        reason = "// the retry exists because opencharly/.github#437"
        neutral = "// the arm is a single action; an existing entry is success"
        bad = [c for c, pats in CLASSES.items() for pat in pats if re.search(pat, pre)]
        good = [c for c, pats in CLASSES.items() for pat in pats if re.search(pat, post)]
        if not bad or good:
            print("self-test FAIL: the pre-fix comment must be flagged and the present-tense one must not", file=sys.stderr)
            return 1
        if not (ISSUE_REASON.search(reason) and CAUSAL.search(reason)):
            print("self-test FAIL: an issue number given as the reason must be flagged", file=sys.stderr)
            return 1
        if ISSUE_REASON.search(neutral) and CAUSAL.search(neutral):
            print("self-test FAIL: a present-tense comment without an issue reason must pass", file=sys.stderr)
            return 1
        print("check-comment-present-state: self-test OK")
        return 0

    found = []
    for rel in paths(a.root):
        found.extend(scan_file(a.root, rel))

    counts = {}
    for h in found:
        counts[h["file"]] = counts.get(h["file"], 0) + 1

    if a.write_baseline:
        with open(os.path.join(a.root, a.baseline), "w", encoding="utf-8") as f:
            json.dump(counts, f, indent=2, sort_keys=True)
            f.write("\n")
        print(f"check-comment-present-state: baseline written ({sum(counts.values())} hit(s))")
        return 0

    try:
        with open(os.path.join(a.root, a.baseline), encoding="utf-8") as f:
            base = json.load(f)
    except FileNotFoundError:
        base = {}

    findings = []
    seen = {}
    for h in found:
        seen[h["file"]] = seen.get(h["file"], 0) + 1
        if seen[h["file"]] > base.get(h["file"], 0):
            findings.append(f"{h['file']}:{h['line']}: {h['class']} narration in a comment")
    for rel, n in base.items():
        if seen.get(rel, 0) < n:
            findings.append(f"{rel}: baseline records {n} hit(s), the tree carries {seen.get(rel, 0)} — lower the baseline")

    if findings:
        for f in findings:
            print(f"FAIL  {f}", file=sys.stderr)
        return 1
    print("check-comment-present-state: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
