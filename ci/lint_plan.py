#!/usr/bin/env python3
"""Which lint configuration judges each Go module of a merged tree.

Usage: lint_plan.py --tree DIR --base DIR --out FILE

DIR of --tree is the pull request merged into its base, or on a manual run its head; DIR of --base is
that base. In each of the two, a module is judged by the configuration at the root, or else by the
nearest one in its directory or above, or else, as a module that was moved, by every one there is.

- The base's configurations are always run.
- Where the pull request's own are not the same ones, all of them are run as well. So one that judges a
  module reaches the base only when it loads and that module passes it.

golangci-lint reads the path patterns of a configuration from the directory the file is in. So a
configuration is the same one only in the same directory. One that does not stand in the tree where
it judges is put there under a new name: in the directory it has in its own tree where it governs
the module, and in the module's where it does not. No file of the tree is changed. A file that a
configuration refers to, as a header template, is read from the tree like the code.

FILE gets five fields per run, each ended by a NUL because a path may hold any other character:
`own` or `base`, the module's directory, the configuration, and the same two in the base, where a run
shows whether the linter refuses the configuration whatever the pull request holds. Those two are empty
for an own run, and for a module the base does not have. Every base run comes before the first own one,
so nothing the linter does for the pull request's comes before the base's judgment.
Exits 1 when a directory or a configuration cannot be read.
"""
import argparse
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


def modules(root):
    return [directory for directory, files in walk(root) if "go.mod" in files]


def judges(found, module):
    """Each configuration that judges the module, after the directory its path patterns count from."""
    home = "." if "." in found else module
    while home and home not in found:
        home = os.path.dirname(home)
    if home in found:
        return [(home, found[home])]
    return [(module, config) for config in found.values()]


def identity(home, config):
    with open(config, "rb") as source:
        return home, os.path.splitext(config)[1], source.read()


def place(whose, config, root, home):
    """The configuration as a file of that directory of the tree: itself, or a copy of it."""
    directory = os.path.normpath(os.path.join(root, home))
    if os.path.dirname(config) == directory:
        return config
    handle, path = tempfile.mkstemp(prefix=f".golangci.{whose}-", suffix=os.path.splitext(config)[1], dir=directory)
    with os.fdopen(handle, "wb") as out, open(config, "rb") as source:
        out.write(source.read())
    return path


def plan(tree, base):
    of_base, of_tree, in_base, own = configs(base), configs(tree), modules(base), []
    # The walk follows no link, so a module it finds is in the tree itself, and so is each directory above it.
    for module in modules(tree):
        theirs, ours = judges(of_base, module), judges(of_tree, module)
        directory = os.path.normpath(os.path.join(tree, module))
        for home, config in theirs:
            there = ("", "")
            if module in in_base:
                there = os.path.normpath(os.path.join(base, module)), place("base", config, base, home)
            yield "base", directory, place("base", config, tree, home), *there
        if {identity(*judge) for judge in ours} != {identity(*judge) for judge in theirs}:
            own += [(directory, home, config) for home, config in ours]
    for directory, home, config in own:
        yield "own", directory, place("own", config, tree, home), "", ""


def main():
    parser = argparse.ArgumentParser()
    for name in ("--tree", "--base", "--out"):
        parser.add_argument(name, required=True)
    args = parser.parse_args()
    args.tree, args.base = os.path.abspath(args.tree), os.path.abspath(args.base)
    runs = list(plan(args.tree, args.base))
    with open(args.out, "wb") as out:
        for run in runs:
            out.write(b"".join(os.fsencode(field) + b"\0" for field in run))
            print("{1!r}: {0} configuration {2!r}".format(*run))
    if not runs:
        print("no Go module under a declared golangci-lint configuration: the declared lint is skipped")


if __name__ == "__main__":
    sys.exit(main())
