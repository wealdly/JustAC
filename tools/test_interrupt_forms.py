"""An interrupt a form swaps (Forever: Feral Charge) is offered only while its shown version
interrupts: Bear Form's charge does, Cat Form's leap does not. Asked when the enemy casts, so a
shift during a fight counts, with the real SpellDB, Forever data and cast tracker."""
from pathlib import Path

from test_forever_defaults import load
from test_render_fixes import WOW_STUBS
from wow_stubs import LuaRuntime

ROOT = Path(__file__).resolve().parent.parent
BASE, BEAR, CAT, BASH, EARTH_SHOCK = 1238122, 16979, 414924, 5211, 8042


def runtime():
    lua = LuaRuntime(unpack_returned_tuples=True)
    lua.execute(WOW_STUBS)
    lua.execute((ROOT / "UI" / "UIAnimations.lua").read_text(encoding="utf-8"))
    # The real SpellDB replaces the stub's before the tracker takes its reference.
    lua.execute("""
        WOW_PROJECT_CAMELOT, WOW_PROJECT_ID = 18, 18
        libs["JustAC-SpellDB"] = nil
        function wipe(t) for k in pairs(t) do t[k] = nil end return t end
        C_SpecializationInfo = { GetSpecialization = function() return 1 end }
        UnitClass = function() return "Druid", "DRUID" end
        libs["JustAC-RotationImport"] = { RankBase = function(id) return id end }
    """)
    for f in ("SpellDB.lua", "Data/InterruptAbilities.lua", "Data/Forever/Defaults.lua",
              "UI/CastInterruptTracker.lua"):
        lua.execute((ROOT / f).read_text(encoding="utf-8"))
    lua.execute("""
        casting = "Fireball"
        known, shows = { [1238122] = true }, {}
        local api = libs["JustAC-BlizzardAPI"]
        api.IsSpellAvailable = function(id) return known[id] == true end
        api.GetDisplaySpellID = function(id) return shows[id] or id end
        api.IsSpellReady = function(id) return not onCooldown[id] end
        DB, Tracker = libs["JustAC-SpellDB"], libs["JustAC-CastInterruptTracker"]
        function shift(id) shows[1238122] = id end
        function resolve() list = DB.ResolveInterruptSpells() end
        function offered(mode)
            now = now + 0.1
            local r = Tracker.EvaluateInterrupt(list, mode or "kickPrefer", now)
            return r.shouldShow and r.spellID or nil
        end
    """)
    return lua


def test_the_form_when_the_enemy_casts_decides() -> None:
    # The list is only rebuilt out of combat, so every start form must serve every later one.
    for start in (None, BEAR, CAT):
        g = runtime().globals()
        g.shift(start)
        g.resolve()
        assert g.list is not None, f"list built while showing {start}"
        g.shift(BEAR)
        assert g.offered() == BEAR, f"built in {start}, Bear Form: the charge interrupts"
        g.shift(CAT)
        assert g.offered() is None, f"built in {start}, Cat Form: the leap does not"
        g.shift(BEAR)
        assert g.offered() == BEAR


def test_the_next_choice_takes_over() -> None:
    lua = runtime()
    lua.execute("known[5211] = true; shift(414924); resolve()")
    g = lua.globals()
    assert g.offered() == BASH, "Cat Form: the stun is next in line"
    assert g.offered("kickOnly") is None
    g.shift(BEAR)
    assert g.offered("kickOnly") == BEAR
    lua.execute("onCooldown[16979] = true")
    assert g.offered("kickOnly") is None, "the shown version's own cooldown counts"


def test_shown_versions_are_classed() -> None:
    db = runtime().globals().DB
    assert db.IsInterruptTypeSpell(BASE) is True and db.IsInterruptTypeSpell(BEAR) is True
    assert db.IsInterruptTypeSpell(CAT) is False
    retail = load(False).eval('LibStub("JustAC-SpellDB")')
    assert retail.IsInterruptTypeSpell(BEAR) is False, "Forever data only"


def test_an_unlisted_swap_keeps_the_interrupt() -> None:
    lua = runtime()
    lua.execute("known = { [8042] = true }; shows[8042] = 999999; resolve()")
    assert lua.globals().offered() == 999999, "a talent's version the data does not judge"


def main() -> None:
    test_the_form_when_the_enemy_casts_decides()
    test_the_next_choice_takes_over()
    test_shown_versions_are_classed()
    test_an_unlisted_swap_keeps_the_interrupt()
    print("interrupt forms: ok")


if __name__ == "__main__":
    main()
