r"""
Deterministically repair missing C# `using` directives after an LLM edit.

WHY THIS EXISTS
---------------
Measured on fabula-ultima-combat, gpt-oss-20b wrote a correct SeededRoller and
correct tests roughly 100% of the time, but omitted one `using` directive on
about 80% of runs - always the same one, always in a newly created file, and
always while a file already open in its context showed that exact import.

Asking the model to fix it does not work: aider's --auto-test produced three
commits, hallucinated a namespace that does not exist, and ended back at the
original error. The retry loop gave it more chances to guess, not more
information.

But a compiler error naming a missing symbol, plus a repo you can grep, is
enough to *derive* the answer. No sampling, no variance. That is this script.

USAGE
    python fix-usings.py                     # build, repair, rebuild
    python fix-usings.py --dry-run           # show what it would add
    python fix-usings.py --repo K:\path\to\repo
"""

import argparse
import os
import re
import subprocess
import sys
from collections import defaultdict

# "Foo.cs(38,41): error CS0103: The name 'DieSize' does not exist ..."
ERROR_RE = re.compile(
    r"^(?P<file>[A-Za-z]:[^(]+\.cs)\((?P<line>\d+),\d+\):\s*error\s+(?P<code>CS\d+):\s*(?P<msg>.*)$"
)

# The two errors that mean "you forgot an import", as opposed to a real bug.
MISSING_NAME_RE = re.compile(r"The name '(?P<sym>[A-Za-z_]\w*)' does not exist")
MISSING_TYPE_RE = re.compile(
    r"The type or namespace name '(?P<sym>[A-Za-z_]\w*)'(?:<[^>]*>)? could not be found"
)

# `namespace Foo.Bar;` (file-scoped) or `namespace Foo.Bar {` (block)
NAMESPACE_RE = re.compile(r"^\s*namespace\s+([A-Za-z_][\w.]*)\s*[;{]", re.M)


def run_build(repo):
    """Return (ok, combined_output). Uses the machine PATH so dotnet resolves."""
    env = dict(os.environ)
    p = subprocess.run(
        ["dotnet", "build", "--nologo", "-v", "q"],
        cwd=repo, capture_output=True, text=True, env=env, shell=True,
    )
    return p.returncode == 0, (p.stdout or "") + (p.stderr or "")


def parse_missing_symbols(build_output):
    """file path -> set of symbols that file could not resolve."""
    wanted = defaultdict(set)
    for line in build_output.splitlines():
        m = ERROR_RE.match(line.strip())
        if not m:
            continue
        for pattern in (MISSING_NAME_RE, MISSING_TYPE_RE):
            hit = pattern.search(m.group("msg"))
            if hit:
                wanted[m.group("file")].add(hit.group("sym"))
                break
    return wanted


def find_declaring_namespace(repo, symbol):
    """
    Find the namespace declaring `symbol`. Returns a set - more than one match
    means the answer is ambiguous and we must NOT guess.
    """
    decl = re.compile(
        r"\b(?:public|internal|sealed|abstract|static|partial|readonly|\s)*"
        r"(?:class|struct|record|interface|enum)\s+" + re.escape(symbol) + r"\b"
    )
    found = set()
    for root, dirs, files in os.walk(repo):
        dirs[:] = [d for d in dirs
                   if d not in (".git", "bin", "obj", "node_modules")]
        for fn in files:
            if not fn.endswith(".cs"):
                continue
            path = os.path.join(root, fn)
            try:
                with open(path, encoding="utf-8", errors="replace") as fh:
                    text = fh.read()
            except OSError:
                continue
            if not decl.search(text):
                continue
            ns = NAMESPACE_RE.search(text)
            if ns:
                found.add(ns.group(1))
    return found


def existing_usings(text):
    return set(re.findall(r"^\s*using\s+([A-Za-z_][\w.]*)\s*;", text, re.M))


def insert_usings(text, namespaces):
    """Add using directives after the last existing one, else at the very top."""
    lines = text.splitlines(keepends=True)
    last_using = -1
    for i, line in enumerate(lines):
        if re.match(r"^\s*using\s+[A-Za-z_][\w.]*\s*;", line):
            last_using = i
        # Stop at the namespace/type declaration - usings must precede it.
        if re.match(r"^\s*(namespace|public|internal|sealed|\[)", line):
            break
    added = "".join(f"using {ns};\n" for ns in sorted(namespaces))
    at = last_using + 1 if last_using >= 0 else 0
    return "".join(lines[:at]) + added + "".join(lines[at:])


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo", default=os.getcwd())
    ap.add_argument("--dry-run", action="store_true")
    a = ap.parse_args()
    repo = os.path.abspath(a.repo)

    print("building...")
    ok, out = run_build(repo)
    if ok:
        print("build already passes - nothing to repair")
        return 0

    wanted = parse_missing_symbols(out)
    if not wanted:
        print("build failed, but not with missing-symbol errors.")
        print("This script only fixes imports; the failure is something else.")
        for line in out.splitlines():
            if ": error " in line:
                print("   " + line.strip())
                break
        return 2

    changed, unresolved = [], []
    for path, symbols in wanted.items():
        if not os.path.isfile(path):
            continue
        with open(path, encoding="utf-8", errors="replace") as fh:
            text = fh.read()
        have = existing_usings(text)
        own_ns = NAMESPACE_RE.search(text)
        own_ns = own_ns.group(1) if own_ns else None

        to_add = set()
        for sym in sorted(symbols):
            cands = find_declaring_namespace(repo, sym)
            # A symbol declared in this file's own namespace needs no import;
            # if it is still unresolved the cause is something else.
            cands -= {own_ns} if own_ns else set()
            cands -= have
            if len(cands) == 1:
                to_add |= cands
            elif len(cands) > 1:
                unresolved.append((sym, f"ambiguous: {', '.join(sorted(cands))}"))
            else:
                unresolved.append((sym, "no declaration found"))

        if to_add:
            print(f"\n{os.path.relpath(path, repo)}")
            for ns in sorted(to_add):
                print(f"   + using {ns};")
            if not a.dry_run:
                with open(path, "w", encoding="utf-8", newline="") as fh:
                    fh.write(insert_usings(text, to_add))
            changed.append(path)

    for sym, why in unresolved:
        print(f"   ! {sym}: {why} - left for a human")

    if a.dry_run:
        print("\n(dry run - nothing written)")
        return 0
    if not changed:
        print("nothing could be repaired automatically")
        return 2

    print("\nrebuilding...")
    ok, out = run_build(repo)
    print("BUILD PASSES" if ok else "still failing:")
    if not ok:
        for line in out.splitlines():
            if ": error " in line:
                print("   " + line.strip())
    return 0 if ok else 2


if __name__ == "__main__":
    sys.exit(main())
