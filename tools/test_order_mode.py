# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""The Order choice: three answers stored in orderExact and orderSinkCooldowns.

Extracts CustomQueue.OrderMode (Options/CustomQueue.lua) and MigrateOrderMode (JustAC.lua).
The fourth combination, adapting while unavailable abilities keep their place, reads and
migrates as Adapt.

Run: python tools/test_order_mode.py
"""
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent


def extract(text, marker):
    start = text.index(marker)
    end = text.index("\nend\n", start)
    return text[start:end + len("\nend\n")]


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute("CustomQueue = {}")
    cq = (ROOT / "Options" / "CustomQueue.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    lua.execute(extract(cq, "function CustomQueue.OrderMode("))
    core = (ROOT / "JustAC.lua").read_text(encoding="utf-8").replace("\r\n", "\n")
    lua.execute(extract(core, "local function MigrateOrderMode(").replace("local function", "function"))
    mode = lua.eval("function(e, s) return CustomQueue.OrderMode({ orderExact = e, orderSinkCooldowns = s }) end")
    migrate = lua.eval("""function(e, s)
        local p = { orderExact = e, orderSinkCooldowns = s }
        MigrateOrderMode(p)
        return CustomQueue.OrderMode(p), p.orderSinkCooldowns
    end""")
    bad = []

    def check(want, got, why):
        if want != got:
            bad.append(f"  FAIL {why}: got {got!r}, want {want!r}")

    check("adapt", mode(None, None), "defaults adapt")
    check("adapt", mode(None, True), "unavailable last alone adapts")
    check("listed", mode(True, None), "exact keeps unavailable last by default")
    check("literal", mode(True, False), "exact without unavailable last is literal")
    check("adapt", mode(None, False), "the dropped combination reads as adapt")
    check("adapt", lua.eval("CustomQueue.OrderMode(nil)"), "no profile adapts")
    check(("adapt", True), migrate(None, False), "the dropped combination migrates to adapt")
    check(("literal", False), migrate(True, False), "literal survives migration")
    check(("listed", None), migrate(True, None), "listed survives migration")

    for line in bad:
        print(line)
    print(f"order mode: {len(bad)} failure(s)")
    return 1 if bad else 0


if __name__ == "__main__":
    raise SystemExit(main())
