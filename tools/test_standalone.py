# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""JustAC runs with no other addon installed: everything it needs at load is in its own TOC.

- The only addons the TOC names are optional, and there is no required dependency.
- Every library its files ask LibStub for is registered by a file JustAC ships, or is asked for
  silently (a second argument of true), so its absence gives nil and not an error.
- No runtime file names another addon of this family: they may read JustAC, never the reverse.

Run: python tools/test_standalone.py
"""
import re
from pathlib import Path

from deploy_runtime import toc_closure

ROOT = Path(__file__).resolve().parent.parent
OPTIONAL_LIBRARIES = {"Masque"}   # used when present
FAMILY = re.compile(r"\bJust(?:Gear|Quest|Junk|Quiet|Loot|Fix|Find|Flow|Share|Smooth|Pawn|GFX|DL)(?![a-z])")


def main():
    toc = (ROOT / "JustAC.toc").read_text(encoding="utf-8")
    assert not re.search(r"^##\s*(?:RequiredDep|Dep|LoadWith)", toc, re.M | re.I), "no required addon"
    assert not FAMILY.search(toc), "the TOC names no addon of this family"
    registered, asked = set(), {}
    files = [Path(f) for f in toc_closure(ROOT / "JustAC.toc") if str(f).endswith(".lua")]
    for path in files:
        path = path if path.is_absolute() else ROOT / path
        text = path.read_text(encoding="utf-8", errors="replace")
        relative = path.relative_to(ROOT)
        names = dict(re.findall(r'\b(\w+)\s*(?:,\s*\w+\s*)?=\s*"([^"\n]+)"', text))
        for quoted, variable in re.findall(r'NewLibrary\(\s*(?:"([^"]+)"|(\w+))', text):
            registered.add(quoted or names.get(variable))
        if relative.parts[0] == "Libs":
            continue
        code = re.sub(r"--[^\n]*", "", text)
        assert not FAMILY.search(code), (str(relative), FAMILY.search(code).group())
        for name, silent in re.findall(r'LibStub(?::GetLibrary)?\(\s*"([^"]+)"\s*(,\s*true)?', code):
            asked.setdefault(name, []).append((str(relative), bool(silent)))
    assert len(files) > 100 and len(asked) > 20, "the TOC was read"
    missing = {name: uses for name, uses in asked.items() if name not in registered}
    loud = {name: [f for f, silent in uses if not silent] for name, uses in missing.items()}
    assert not any(loud.values()), ("not shipped, and an error when absent", loud)
    assert set(missing) <= OPTIONAL_LIBRARIES, ("not shipped", missing)
    print(f"standalone: {len(files)} files, {len(asked)} libraries asked for, "
          f"none missing but the optional {', '.join(sorted(missing)) or 'ones'}")


if __name__ == "__main__":
    main()
