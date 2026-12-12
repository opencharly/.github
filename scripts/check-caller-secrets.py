#!/usr/bin/env python3
"""check-caller-secrets.py — a reusable workflow receives every secret it reads.

A called workflow sees only the secrets its caller passes: `secrets.X` inside it resolves to the
empty string when X is not declared under `on.workflow_call.secrets`, or when the caller passes an
explicit list without X. Nothing fails at that point; the step that reads the empty value fails
later, or does nothing. For the org-required caller that is every pull request in every repository
the org ruleset targets, and the run that would show it reads the caller from `main`.

So the check runs offline, on the tree:
  - every workflow with `on.workflow_call` declares each `secrets.X` it reads (GITHUB_TOKEN aside);
  - every `uses:` of a workflow in THIS repository by a workflow in THIS repository that passes an
    explicit `secrets:` map passes each secret the called workflow reads, and only declared ones
    (`secrets: inherit` passes every secret).
`--self-test` proves it fires on an undeclared read and on an unpassed read, and stays green on a
matching pair.

Exit 0 clean, 1 findings.
"""

import pathlib
import re
import sys

import yaml

SELF = re.compile(r"^(?:opencharly/\.github/|\./)\.github/workflows/([^@]+\.ya?ml)(?:@.*)?$")
EXPR = re.compile(r"\$\{\{(.*?)\}\}", re.S)
SECRET = re.compile(r"\bsecrets\.([A-Za-z_][A-Za-z0-9_]*)")
BUILTIN = {"GITHUB_TOKEN"}


def triggers(doc):
    # YAML 1.1 reads the bare key `on` as the boolean true.
    on = doc.get("on", doc.get(True))
    return on if isinstance(on, dict) else {}


def reads(text):
    """The secrets a workflow's expressions read."""
    out = set()
    for expr in EXPR.findall(text):
        out.update(SECRET.findall(expr))
    return out - BUILTIN


def declared(doc):
    call = triggers(doc).get("workflow_call")
    if not isinstance(call, dict):
        return None  # not a reusable workflow
    return set((call.get("secrets") or {}).keys())


def problems(name, text, doc, tree):
    out = []
    decl = declared(doc)
    if decl is not None:
        for s in sorted(reads(text) - decl):
            out.append(f"{name}: reads secrets.{s} but does not declare it under on.workflow_call.secrets — it resolves empty")
    for job_id, job in (doc.get("jobs") or {}).items():
        m = SELF.match(str((job or {}).get("uses", "")))
        if not m or m.group(1) not in tree:
            continue
        called_name = m.group(1)
        called_text, called_doc = tree[called_name]
        passed = (job or {}).get("secrets")
        if passed == "inherit":
            continue
        passed = set((passed or {}).keys())
        for s in sorted(reads(called_text) - passed):
            out.append(f"{name} job {job_id}: calls {called_name}, which reads secrets.{s}, without passing it")
        for s in sorted(passed - (declared(called_doc) or set())):
            out.append(f"{name} job {job_id}: passes secrets.{s}, which {called_name} does not declare")
    return out


def check_tree(root):
    tree = {}
    for p in sorted((root / ".github" / "workflows").glob("*.y*ml")):
        text = p.read_text(encoding="utf-8")
        tree[p.name] = (text, yaml.safe_load(text) or {})
    found = []
    for name, (text, doc) in tree.items():
        found.extend(problems(name, text, doc, tree))
    return found


def self_test():
    called = "on:\n  workflow_call:\n    secrets:\n      A:\n        required: false\njobs:\n  j:\n    runs-on: x\n    steps:\n      - run: echo ${{ secrets.A }} ${{ secrets.B }}\n"
    caller = "on: pull_request\njobs:\n  c:\n    uses: ./.github/workflows/called.yml\n    secrets:\n      A: ${{ secrets.A }}\n"
    tree = {"called.yml": (called, yaml.safe_load(called)), "caller.yml": (caller, yaml.safe_load(caller))}
    bad = problems("called.yml", called, tree["called.yml"][1], tree) + problems("caller.yml", caller, tree["caller.yml"][1], tree)
    if not any("reads secrets.B but does not declare" in b for b in bad):
        print(f"FAIL: self-test missed the undeclared read: {bad}", file=sys.stderr)
        return 1
    if not any("which reads secrets.B, without passing it" in b for b in bad):
        print(f"FAIL: self-test missed the unpassed read: {bad}", file=sys.stderr)
        return 1
    called_ok = called.replace("      A:\n        required: false\n", "      A:\n        required: false\n      B:\n        required: true\n")
    caller_ok = caller + "      B: ${{ secrets.B }}\n"
    tree = {"called.yml": (called_ok, yaml.safe_load(called_ok)), "caller.yml": (caller_ok, yaml.safe_load(caller_ok))}
    good = problems("called.yml", called_ok, tree["called.yml"][1], tree) + problems("caller.yml", caller_ok, tree["caller.yml"][1], tree)
    if good:
        print(f"FAIL: self-test fired on a matching pair: {good}", file=sys.stderr)
        return 1
    print("check-caller-secrets self-test: OK (fires on an undeclared read and on an unpassed read; green on a matching pair)")
    return 0


def main(argv):
    if argv[1:] == ["--self-test"]:
        return self_test()
    root = pathlib.Path(argv[1]) if len(argv) > 1 else pathlib.Path(__file__).resolve().parent.parent
    found = check_tree(root)
    for f in found:
        print(f"FAIL  {f}")
    if found:
        print(f"check-caller-secrets: {len(found)} finding(s)")
        return 1
    print("check-caller-secrets: OK")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
