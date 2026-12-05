# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
# Basic and advanced settings (Options.ApplyTiers in Options/Core.lua), checked on the real option
# tree of each client as tools/gen_options_map.py builds it outside the game.
#
# Run: python tools/test_options_tiers.py
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
import gen_options_map as g  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent


def basic_paths():
    text = (ROOT / "Options" / "Core.lua").read_text(encoding="utf-8")
    block = text[text.index("local BASIC = {}"):text.index("BASIC[path] = true")]
    return set(re.findall(r'"([a-zA-Z0-9_.]+)"', block))


def sorted_children(lua, node):
    items = [(str(k), v) for k, v in node.args.items() if lua.eval("type")(v) == "table"]
    return sorted(items, key=lambda kv: (kv[1].order if isinstance(kv[1].order, (int, float)) else 100, kv[0]))


def check(forever):
    lua = g.load_tree(forever)
    G = lua.globals()
    opts = G.libs["JustAC-Options"]
    db_global = G.addon.db["global"]
    found = set()

    def hidden(node, advanced):
        db_global.showAdvanced = advanced
        return g.resolve(lua, node, "hidden") is True

    def walk(node, path, tab):
        for key, child in sorted_children(lua, node):
            p = path + key
            found.add(p)
            advanced = bool(opts.IsAdvanced(child))
            if tab in ("abilities", "profiles"):
                assert not advanced, "untiered page tiered: " + p
            if advanced:
                assert hidden(child, False), "advanced shows with the switch off: " + p
            if child.type == "group" and child.args is not None:
                walk(child, p + ".", tab or key)
        # With the switch off a shown header always has a shown control after it.
        kids = sorted_children(lua, node)
        for i, (key, child) in enumerate(kids):
            if child.type != "header" or opts.IsAdvanced(child) or not g.clean(g.resolve(lua, child, "name")):
                continue
            seg = []
            for k2, c2 in kids[i + 1:]:
                if c2.type == "header":
                    break
                seg.append(c2)
            controls = [c for c in seg if c.type not in ("description",)]
            if controls:
                assert any(not opts.IsAdvanced(c) for c in controls), "orphan header: " + path + key

    walk(G.Tree, "", None)

    # With the switch off, by every node's own rules too, no shown box is left without a
    # shown control (headers, notes and Reset buttons do not count).
    def shown_controls(node, path):
        count = 0
        for key, child in sorted_children(lua, node):
            if hidden(child, False):
                continue
            if child.type == "group" and child.args is not None:
                inner = shown_controls(child, path + key + ".")
                assert inner or path == "" and key in ("abilities", "profiles"), "empty box shown: " + path + key
                count += inner
            elif (child.type not in ("header", "description") and key != "resetDefaults"
                  or child.dialogControl or key.endswith("List")):   # a list widget, unregistered here
                count += 1
        return count

    shown_controls(G.Tree, "")

    def node(path):
        n = G.Tree
        for part in path.split("."):
            n = n.args[part]
        return n

    # The switch itself is basic, saved account-wide, and shows everything.
    sw = node("general.showAdvanced")
    assert not opts.IsAdvanced(sw)
    sw.set(None, True)
    assert db_global.showAdvanced is True and sw.get() is True
    sw.set(None, False)
    assert db_global.showAdvanced is None and sw.get() is False
    db_global.showAdvanced = True
    for p in ("disruption.includeFears", "display.shared", "offensive.burst"):
        assert opts.IsAdvanced(node(p)) and not hidden(node(p), True), p

    # Spell-list rows take their list's tier; whole advanced pages hide.
    for p in ("defensiveHeader", "defensiveInfo", "defensiveList", "defensiveAdd", "defensiveRestore"):
        assert not opts.IsAdvanced(node("defensives.general.spellListGroup." + p)), p
    for p in ("grouphelpInfo", "grouphelpList", "grouphelpAdd", "grouphelpRestore"):
        assert opts.IsAdvanced(node("defensives.general.groupHelpGroup." + p)), p
    assert not opts.IsAdvanced(node("defensives.general.groupHelpGroup.groupHeals"))
    # No class here, so no group heals: the basic box empties and hides with the switch
    # off, and shows its advanced list with it on.
    assert hidden(node("defensives.general.groupHelpGroup"), False)
    assert not hidden(node("defensives.general.groupHelpGroup"), True)
    assert not opts.IsAdvanced(node("display.main.resetDefaults")), "a page with basic controls keeps Reset"

    # Input moved to Shared Behavior: its Reset puts both back and redraws the hotkey text.
    lua.execute("""
        addon.db.profile.inputPreference, addon.db.profile.gamepadIconStyle = "keyboard", "playstation"
        hotkeysInvalidated = 0
        addon.db.defaults = Defaults   -- the Reset reads the shipped defaults
        libs["JustAC-UIRenderer"] = { InvalidateHotkeyCache = function() hotkeysInvalidated = hotkeysInvalidated + 1 end }
    """)
    node("display.shared.resetDefaults").func()
    assert G.addon.db.profile.inputPreference == "auto" and G.addon.db.profile.gamepadIconStyle == "xbox"
    assert G.hotkeysInvalidated == 1, "hotkey labels redraw for the reset input type"
    return found


if __name__ == "__main__":
    seen = check(False) | check(True)
    stale = basic_paths() - seen
    assert not stale, "BASIC names controls that no longer exist: %s" % sorted(stale)
    print("options tiers: advanced hidden with the switch off, no orphan headers, lists follow, basic set current")
