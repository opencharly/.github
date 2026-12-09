#!/usr/bin/env python3
"""check-caller-permissions.py — the org-required caller grants every permission the reusable declares.

GitHub validates a called workflow's DECLARED permissions against its caller's grant when the run
starts, not the API calls its jobs make: a job of the reusable that declares a scope above what the
calling job grants fails the WHOLE run at startup, with zero jobs and no verdict. For the org-required
caller that is every pull request in every repository the org ruleset targets, and the run that would
have caught it never happens, because the ruleset reads the caller from `main`: a pull request that
changes the caller is still judged by the old one.

So the check runs offline, on the tree: every `uses:` of a workflow in THIS repository by a workflow
in THIS repository is resolved, and each job of the called workflow — its own `permissions:`, or the
called workflow's top-level block it inherits — must be at or below the calling job's grant, scope by
scope (none < read < write). `--self-test` proves it fires on a read grant under a write declaration
and stays green on a matching pair.
"""
import pathlib
import re
import sys

import yaml

LEVEL = {"none": 0, "read": 1, "write": 2}
SELF = re.compile(r"^(?:opencharly/\.github/|\./)\.github/workflows/([^@]+\.ya?ml)(?:@.*)?$")


def grant(perms):
    """Map a `permissions:` value to {scope: level}; None means "not set"."""
    if perms is None:
        return None
    if isinstance(perms, str):
        lvl = {"read-all": 1, "write-all": 2}.get(perms)
        if lvl is None:
            raise ValueError(f"unknown permissions shorthand {perms!r}")
        return {"*": lvl}
    return {k: LEVEL[str(v)] for k, v in (perms or {}).items()}


def level(g, scope):
    if g is None:
        return 0
    return g.get(scope, g.get("*", 0))


def problems(caller_name, caller, called_name, called):
    """Each (caller job, called job, scope, granted, declared) where the declaration exceeds the grant."""
    out = []
    top = grant(called.get("permissions"))
    for cjob_name, cjob in (caller.get("jobs") or {}).items():
        uses = str(cjob.get("uses") or "")
        m = SELF.match(uses)
        if not m or m.group(1) != called_name:
            continue
        given = grant(cjob.get("permissions"))
        if given is None:
            given = grant(caller.get("permissions"))
        for job_name, job in (called.get("jobs") or {}).items():
            declared = grant(job.get("permissions")) if "permissions" in job else top
            for scope in sorted((declared or {}).keys()):
                if level(declared, scope) > level(given, scope):
                    out.append((caller_name, cjob_name, called_name, job_name, scope,
                                level(given, scope), level(declared, scope)))
    return out


def check_tree(root):
    wf = pathlib.Path(root) / ".github" / "workflows"
    docs = {p.name: yaml.safe_load(p.read_text()) or {} for p in sorted(wf.glob("*.y*ml"))}
    found = []
    for caller_name, caller in docs.items():
        for cjob in (caller.get("jobs") or {}).values():
            m = SELF.match(str(cjob.get("uses") or ""))
            if m and m.group(1) in docs:
                found += problems(caller_name, caller, m.group(1), docs[m.group(1)])
    return sorted(set(found))


def report(found):
    names = {v: k for k, v in LEVEL.items()}
    for caller, cjob, called, job, scope, given, declared in found:
        print(f"FAIL: {caller} job {cjob} grants {scope}: {names[given]}, but {called} job {job} "
              f"declares {scope}: {names[declared]} — GitHub refuses the run at startup", file=sys.stderr)


def self_test():
    caller = yaml.safe_load("""
jobs:
  validate:
    permissions: {contents: read, pull-requests: write}
    uses: opencharly/.github/.github/workflows/called.yml@main
""")
    called_write = yaml.safe_load("""
permissions: {contents: read}
jobs:
  validate: {permissions: {contents: read, pull-requests: write}}
  arm: {permissions: {contents: write}}
""")
    called_read = yaml.safe_load("""
permissions: {contents: read}
jobs:
  validate: {permissions: {contents: read, pull-requests: write}}
  inherits: {}
""")
    bad = problems("caller.yml", caller, "called.yml", called_write)
    if [(p[3], p[4]) for p in bad] != [("arm", "contents")]:
        print(f"FAIL: self-test missed the write declaration under a read grant: {bad}", file=sys.stderr)
        return 1
    if problems("caller.yml", caller, "called.yml", called_read):
        print("FAIL: self-test fired on a matching grant", file=sys.stderr)
        return 1
    # The SHIPPED tagger against the OLDEST installed caller's ceiling (`contents: write`,
    # `pull-requests: read`). An installed copy is updated only by the reconcile script, so the
    # reusable's declarations must clear the oldest ceiling, not only the canonical template's.
    shipped = pathlib.Path(__file__).resolve().parent.parent / ".github/workflows/tag-on-merge.yml"
    if shipped.exists():
        called = yaml.safe_load(shipped.read_text()) or {}
        old_caller = {"permissions": {"contents": "write", "pull-requests": "read"},
                      "jobs": {"tag": {"uses": "opencharly/.github/.github/workflows/tag-on-merge.yml@main"}}}
        bad = problems("old-caller.yml", old_caller, "tag-on-merge.yml", called)
        if bad:
            names = {v: k for k, v in LEVEL.items()}
            for _caller, _cjob, _called, job, scope, given, declared in bad:
                print(f"FAIL: tag-on-merge.yml job {job} declares {scope}: {names[declared]} above the "
                      f"oldest installed caller's {names[given]} — every repository that has not run "
                      "the reconcile script would fail the run at startup", file=sys.stderr)
            return 1
    print("check-caller-permissions self-test: OK (fires on a read grant under a write declaration; "
          "green on a matching pair; the shipped tagger clears the oldest installed caller's ceiling)")
    return 0


def main(argv):
    if argv[1:] == ["--self-test"]:
        return self_test()
    root = argv[1] if len(argv) > 1 else str(pathlib.Path(__file__).resolve().parent.parent)
    found = check_tree(root)
    if found:
        report(found)
        return 1
    print("check-caller-permissions: OK (every same-repo caller grants each scope its reusable's jobs declare)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
