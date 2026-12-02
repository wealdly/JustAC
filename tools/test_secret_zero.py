# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# BlizzardAPI.IsSecretZero (BlizzardAPI/SecretValues.lua), run outside the game against the real
# file: right while a secret empty string reads back as nothing, unknown once it reads back as text.
#
# Run: python tools/test_secret_zero.py
import sys
from pathlib import Path

from lupa import LuaRuntime  # type: ignore[import-not-found]

ROOT = Path(__file__).resolve().parent.parent

PRELUDE = r"""
local libs = {}
LibStub = setmetatable({ NewLibrary = function(_, n) libs[n] = libs[n] or {}; return libs[n] end },
    { __call = function(_, n) return libs[n] end })
local B = LibStub:NewLibrary("JustAC-BlizzardAPI")
local function wrap(v) return { secret = v } end
secretwrap = wrap
B.IsSecretValue = function(v) return type(v) == "table" and v.secret ~= nil end
function issecretvalue(v) return B.IsSecretValue(v) end
function geterrorhandler() return function(e) error(e) end end
now = 1
function GetTime() return now end
C_StringUtil = { TruncateWhenZero = function(v)
    local n = v.secret or v
    return wrap(math.floor(n) == 0 and "" or tostring(math.floor(n)))
end }
emptyReadsAsText = false
probes = 0
function CreateFrame()
    local f = {}
    function f:Hide() end
    function f:RegisterEvent() end
    function f:RegisterUnitEvent() end
    function f:SetScript() end
    function f:CreateFontString()
        local fs = {}
        function fs:GetFontObject() return true end
        function fs:ClearText() self.text = nil end
        function fs:SetText(t) self.text = t; probes = probes + 1 end
        function fs:GetText()
            if type(self.text) == "table" and self.text.secret == "" and not emptyReadsAsText then return nil end
            return self.text
        end
        return fs
    end
    return f
end
"""


def main():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(PRELUDE)
    lua.execute((ROOT / "BlizzardAPI" / "SecretValues.lua").read_text(encoding="utf-8"))
    g = lua.globals()
    zero = lua.eval('function(n) return LibStub("JustAC-BlizzardAPI").IsSecretZero(n and secretwrap(n)) end')
    bad = []

    def check(ok, why):
        if not ok:
            bad.append(why)

    check(zero(0) is True and zero(100) is False, "works: zero and non-zero")
    g.probes = 0
    for _ in range(5):
        zero(100)
    check(g.probes == 5, ("the check runs once per frame", g.probes))
    g.emptyReadsAsText, g.now = True, 2
    check(zero(0) is None and zero(100) is None, "a secret zero reads as text: no answer, never 'below'")
    check(lua.eval('LibStub("JustAC-BlizzardAPI").IsSecretZero(0)') is True, "plain numbers are unaffected")
    g.emptyReadsAsText, g.now = False, 3
    check(zero(0) is True and zero(100) is False, "and it recovers")
    lua.execute("hundred = secretwrap(100); secretwrap = nil; now = 4")
    check(lua.eval('LibStub("JustAC-BlizzardAPI").IsSecretZero(hundred)') is False, "no secretwrap: trusted as before")

    for why in bad:
        print("  FAIL", why)
    print("secret zero: %d failure(s)" % len(bad))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
