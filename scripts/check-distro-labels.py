#!/usr/bin/env python3
"""check-distro-labels.py — the requires:distro-* labels equal spec's #Distros vocabulary.

The taxonomy's `requires:distro-<id>` labels, the issue form's `requires_values`
distro entries, and the ids of spec's `schema/distro_vocab.cue` #Distros map are one
set: a label names a host distro id the closed schema accepts, and every accepted id
has its label.

  scripts/check-distro-labels.py --taxonomy labels/taxonomy.json --distro-vocab distro_vocab.cue
  scripts/check-distro-labels.py --self-test

Exit 0 clean, 1 findings, 2 usage.
"""

import argparse
import json
import re
import sys
import tempfile
from pathlib import Path

PREFIX = "requires:distro-"
DISTROS_HEAD = re.compile(r"^#Distros:\s*\{\s*(?://.*)?$")
DISTRO_KEY = re.compile(r"^\t([a-z][a-z0-9]*):\s*\{")


def distro_ids(cue: str) -> list[str]:
    """Top-level keys of the #Distros map in spec's schema/distro_vocab.cue."""
    lines = cue.splitlines()
    ids: list[str] = []
    started = False
    for line in lines:
        if not started:
            if DISTROS_HEAD.match(line):
                started = True
            continue
        if line.startswith("}"):
            break
        m = DISTRO_KEY.match(line)
        if m:
            ids.append(m.group(1))
    if not started:
        raise ValueError("no #Distros map found in the distro vocabulary file")
    return sorted(ids)


def taxonomy_ids(tax: dict) -> tuple[list[str], list[str]]:
    labels = sorted(
        name[len(PREFIX):]
        for name in (l.get("name", "") for l in tax.get("labels", []))
        if name.startswith(PREFIX)
    )
    form = sorted(
        v[len(PREFIX):]
        for v in tax.get("issue_form", {}).get("requires_values", [])
        if isinstance(v, str) and v.startswith(PREFIX)
    )
    return labels, form


def check(tax: dict, cue: str) -> list[str]:
    distros = distro_ids(cue)
    labels, form = taxonomy_ids(tax)
    out: list[str] = []
    for what, got in (("label", labels), ("issue_form.requires_values", form)):
        missing = sorted(set(distros) - set(got))
        extra = sorted(set(got) - set(distros))
        if missing:
            out.append(f"{what}: no requires:distro-* entry for #Distros id(s) {', '.join(missing)}")
        if extra:
            out.append(f"{what}: requires:distro-* id(s) not in #Distros: {', '.join(extra)}")
    return out


def self_test() -> int:
    good_cue = '#Distros: { // @go(-)\n\tarch: {format: "pac"}\n\tfedora: {format: "rpm"}\n}\n'
    good_tax = {
        "labels": [{"name": "requires:distro-arch"}, {"name": "requires:distro-fedora"}],
        "issue_form": {"requires_values": ["requires:distro-arch", "requires:distro-fedora"]},
    }
    bad_tax = {
        "labels": [
            {"name": "requires:distro-arch"},
            {"name": "requires:distro-alpine"},
        ],
        "issue_form": {"requires_values": ["requires:distro-arch", "requires:distro-alpine"]},
    }
    bad = 0
    if check(good_tax, good_cue):
        print("  FAIL  the control accepted a matching taxonomy and vocabulary", file=sys.stderr)
        bad += 1
    else:
        print("  PASS  a matching taxonomy and vocabulary is clean")
    findings = check(bad_tax, good_cue)
    want = [
        "label: no requires:distro-* entry for #Distros id(s) fedora",
        "label: requires:distro-* id(s) not in #Distros: alpine",
        "issue_form.requires_values: no requires:distro-* entry for #Distros id(s) fedora",
        "issue_form.requires_values: requires:distro-* id(s) not in #Distros: alpine",
    ]
    if findings != want:
        print(f"  FAIL  the control's findings differ:\n    got  {findings}\n    want {want}", file=sys.stderr)
        bad += 1
    else:
        print("  PASS  a vocabulary mismatch fails with one finding per place")
    # The same control against files, as the workflow step runs it.
    with tempfile.TemporaryDirectory() as d:
        cue_path = Path(d) / "distro_vocab.cue"
        tax_path = Path(d) / "taxonomy.json"
        cue_path.write_text(good_cue, encoding="utf-8")
        tax_path.write_text(json.dumps(bad_tax), encoding="utf-8")
        rc = run_file(tax_path, cue_path)
        if rc != 1:
            print(f"  FAIL  a mismatched taxonomy exited {rc}, want 1", file=sys.stderr)
            bad += 1
        else:
            print("  PASS  a mismatched taxonomy exits 1")
    return 1 if bad else 0


def run_file(taxonomy: Path, vocab: Path) -> int:
    try:
        tax = json.loads(taxonomy.read_text(encoding="utf-8"))
        cue = vocab.read_text(encoding="utf-8")
        findings = check(tax, cue)
    except (OSError, ValueError) as e:
        print(f"check-distro-labels: {e}", file=sys.stderr)
        return 2
    for f in findings:
        print(f"check-distro-labels: {f}")
    if findings:
        return 1
    print("check-distro-labels: OK — requires:distro-* labels equal #Distros")
    return 0


def main() -> int:
    ap = argparse.ArgumentParser(add_help=True)
    ap.add_argument("--taxonomy", type=Path)
    ap.add_argument("--distro-vocab", type=Path)
    ap.add_argument("--self-test", action="store_true")
    a = ap.parse_args()
    if a.self_test:
        return self_test()
    if not a.taxonomy or not a.distro_vocab:
        print("usage: check-distro-labels.py --taxonomy FILE --distro-vocab FILE | --self-test", file=sys.stderr)
        return 2
    return run_file(a.taxonomy, a.distro_vocab)


if __name__ == "__main__":
    sys.exit(main())
