#!/usr/bin/env python3
"""Which lint configuration judges each Go module of a merged tree.

Usage: lint_plan.py --tree DIR --base DIR --out FILE

DIR of --tree is the pull request merged into its base; DIR of --base holds the .golangci.* files of
that base. A module is governed by the configuration at the root, or else by the nearest one in its
directory or above. That is asked of both trees:

- The base's judges the module. A module that none of the base's governs, as one the pull request
  moves, is judged by every configuration of the base.
- The pull request's own judges it as well where it differs, so one that governs a module reaches the
  base only when it loads and the module passes it. Where the base has none, it is the only one.

golangci-lint reads the path patterns of a configuration from the directory the file is in. So each
configuration of the base is put into the tree under a new name: in the directory it has in the base
where it governs the module, and in the module's own where it does not. No file of the tree is changed.
A file that a configuration refers to, as a header template, is read from the tree like the code.

FILE gets three fields per run, each ended by a NUL because a path may hold any other character:
`own` or `base`, the module's directory, the configuration. Every base run comes before the first own
one, because a configuration can make the linter write files: the pull request's must find all of the
base's judgment done.
Exits 1 when a directory cannot be read.
"""
import argparse
import filecmp
import os
import sys
import tempfile

# The order golangci-lint takes them in when a directory has several.
NAMES = (".golangci.json", ".golangci.toml", ".golangci.yaml", ".golangci.yml")


def refuse(error):
    raise error


def walk(root):
    for directory, dirs, files in os.walk(root, onerror=refuse):
        dirs[:] = sorted(d for d in dirs if d != ".git")
        yield os.path.relpath(directory, root), files


def configs(root):
    """The configuration of each directory that has one."""
    found = {}
    for directory, files in walk(root):
        names = [n for n in NAMES if n in files]
        if names:
            found[directory] = os.path.normpath(os.path.join(root, directory, names[0]))
    return found


def governing(found, module):
    if "." in found:
        return found["."]
    while module and module not in found:
        module = os.path.dirname(module)
    return found.get(module)


def put(config, directory):
    handle, path = tempfile.mkstemp(prefix=".golangci.base-", suffix=os.path.splitext(config)[1], dir=directory)
    with os.fdopen(handle, "wb") as out, open(config, "rb") as source:
        out.write(source.read())
    return path


def plan(tree, base):
    of_base, of_tree, last = configs(base), configs(tree), []
    # The walk follows no link, so a module it finds is in the tree itself, and so is each directory above it.
    for module in [d for d, files in walk(tree) if "go.mod" in files]:
        nearest = governing(of_base, module)
        judges = [nearest] if nearest else list(of_base.values())
        own = governing(of_tree, module)
        if own and not any(filecmp.cmp(own, judge, shallow=False) for judge in judges):
            last.append(("own", module, own))
        for judge in judges:
            home = os.path.relpath(os.path.dirname(judge), base) if nearest else module
            yield "base", module, put(judge, os.path.normpath(os.path.join(tree, home)))
    yield from last


def main():
    parser = argparse.ArgumentParser()
    for name in ("--tree", "--base", "--out"):
        parser.add_argument(name, required=True)
    args = parser.parse_args()
    args.tree, args.base = os.path.abspath(args.tree), os.path.abspath(args.base)
    runs = list(plan(args.tree, args.base))
    with open(args.out, "wb") as out:
        for whose, module, config in runs:
            for field in (whose, os.path.normpath(os.path.join(args.tree, module)), config):
                out.write(os.fsencode(field) + b"\0")
            print(f"{module!r}: {whose} configuration {config!r}")
    if not runs:
        print("no Go module under a declared golangci-lint configuration: the declared lint is skipped")


if __name__ == "__main__":
    sys.exit(main())
