#!/usr/bin/env python3
# tools/gen_simc_rotations.py
#
# Generate per-spec SimC PRIORITY LISTS (ordered, with secret-safe gates) for every
# spec, to REFINE Blizzard's Assisted Combat fixed queue - reorder positions 2+ by
# SimC priority rank and gate each entry by the conditions we can actually evaluate.
# This is NOT a replacement queue: the ORDER and the secret-safe gates are the
# product; a condition we cannot read (remaining durations above all) delegates to AC,
# which reads the real state. Resource and stack thresholds are gates (classify_atom).
#
# Per spec we emit up to three context lists matching JustAC's engaged-enemy tiers:
#   st (1 target) / cleave (2) / aoe (3+).
# A context list is omitted when identical to another (the runtime falls back
# aoe->st, cleave->aoe->st), so specs that don't distinguish cleave stay lean.
#
# Pipeline per ActionPriorityLists/default/<class>_<spec>.simc:
#   parse -> flatten the call graph per target tier (target-count gates decide which
#   calls apply at k enemies; each line keeps the talents / hero tree it is for in `b`,
#   and RotationImport drops the lines the build lacks)
#   -> resolve tokens to spell ids via tools/simc_bridge
#   (client-data universe + curated residue) -> classify each if= into secret-safe
#   gates -> emit Data/SimcRotations.lua.
#
# Unresolved tokens are REPORTED, never fatal: an ability we can't resolve simply
# isn't ranked and keeps AC's order (fail-safe). Curate core-spell misses in CURATED.
#
# Usage: python tools/gen_simc_rotations.py [--print] [--spec druid_feral]
import re, os, sys, glob, itertools

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
APL_DIR = os.path.join(ROOT, "tools", "simc-apl")
CSV_DIR = os.path.join(ROOT, "Documentation", "wow_spell_csv")
sys.path.insert(0, os.path.join(ROOT, "tools"))
from simc_bridge import SimcBridge, slug, CLASS_ID  # noqa: E402

TIERS = [("st", 1), ("cleave", 2), ("aoe", 3)]

# Non-rotational actions to skip (flow control, racials, trinkets, forms, setup).
# Interrupts are handled by JustAC's dedicated interrupt system (Data/InterruptAbilities.lua),
# NOT the rotation queue, so the pure interrupt tokens are skipped here - EXCEPT avengers_shield,
# which is also Protection Paladin's core rotational builder and must keep ranking.
SKIP = set("""
variable snapshot_stats sequence strict_sequence wait wait_until_ready pool_resource
cycling_variable retarget retarget_auto_attack auto_attack auto_shot start_moving stop_moving
move_to_max_range pick_up_fragment use_item use_items potion healthstone health_potion
cancel_buff cancel_action invoke_external_buff do_treacherous_transmitter_task
any_dnd any_blink call_action_list run_action_list
berserking blood_fury arcane_torrent ancestral_call fireblood bag_of_tricks
lights_judgment gift_of_the_naaru stoneform will_of_the_forsaken haymaker
rocket_barrage arcane_pulse thorn_bloom bag trinket1 trinket2 counterstrike_totem
cat_form bear_form moonkin_form travel_form prowl shadowmeld summon_pet apply_poison
counterspell kick pummel mind_freeze wind_shear skull_bash rebuke disrupt muzzle quell
silence solar_beam spear_hand_strike counter_shot spell_lock
""".split())

# Defensives, tank active-mitigation, gap-closers/movement, and pure utility - all owned
# by JustAC's own systems (DefensiveEngine / GapCloserEngine), so they must not clutter the
# damage rotation. Grounded against SpellDB.CLASS_DEFENSIVE_DEFAULTS / CLASS_GAPCLOSER_DEFAULTS.
# ONLY unambiguously non-offensive abilities are here: anything with a real DPS role is kept,
# even if defensive-flavored (death_strike, soul_cleave, fiery_brand, eye_of_tyr, shadowstrike,
# fel_rush, felblade, harpoon, infernal_strike, flying_serpent_kick, touch_of_karma). NOTE the
# token `metamorphosis` is deliberately NOT here - it is Havoc's DPS burst as well as Vengeance's
# survival CD, and SKIP is by token (global), so cutting it would break Havoc.
SKIP |= set("""
ardent_defender barkskin celestial_brew charge chi_torpedo demon_spikes desperate_prayer
earth_elemental heroic_leap ignore_pain ironfur last_stand purifying_brew regrowth roll
rune_tap shield_block shield_wall sprint tombstone vampiric_blood verdant_embrace word_of_glory
antimagic_shell
stealth bloodlust heroism spiritwalkers_grace lightning_shield natures_swiftness
hover black_ox_brew frenzied_regeneration survival_instincts
""".split())

# Per-spec curated token->id residue: form variants (_cat/_bear), talent override
# chains whose SimC cast id is downstream of the trait definition, cross-spec name
# collisions, and SimC short aliases. The client-data universe auto-resolves the
# rest and refreshes between patches. Grow this from the coverage report's residue.
CURATED = {
    "DRUID_2": {  # Feral
        "swipe_cat": 106785, "thrash_cat": 106830, "moonfire_cat": 155625,
        "berserk": 106951, "brutal_slash": 202028, "adaptive_swarm": 391888,
        "incarnation": 102543, "bs_inc": 106951,
        "incarnation_guardian_of_ursoc": None,  # see DRUID_3: shared `bs_inc` alias
    },
    # Cast ids not name-reachable in the spec universe (export-gapped trait node, form
    # variant, rework, or an old same-name spell shadows it). Ground-truthed against JustAC's
    # own generated Data tables. NOTE: actionbar-override abilities (Annihilation, Death Sweep,
    # Thunder Blast, Tempest, Crushing Blow, Comet Storm, Hammer of Light, Templar's Slash,
    # Primordial Storm, ...) are NOT listed here - SimcBridge now resolves them automatically
    # from the DB2 override effects (SpellEffect EffectAura=332, followed through the cast's
    # trigger chain), so they need no curation and auto-refresh each patch.
    "DEATHKNIGHT_1": {"blooddrinker": 206931, "bonestorm": 194844, "rune_tap": 194679, "tombstone": 219809},
    "DEATHKNIGHT_3": {"raise_abomination": 288853, "summon_gargoyle": 49206, "unholy_assault": 207289},
    "DEMONHUNTER_1": {"fel_barrage": 258925, "glaive_tempest": 342817, "reavers_glaive": 442294},
    "DEMONHUNTER_2": {"bulk_extraction": 320341, "reavers_glaive": 442294, "shear": 203782},
    # Devourer: the trait-tree export joins only same-named PASSIVE shadow records
    # for these casts, so the universe walk can't reach them. CSV name+castability
    # grounded at live 12.0.7.68887 (passives excluded via SPELL_ATTR0_PASSIVE),
    # cross-checked against live rotation-guide spell ids - 2026-08-02.
    "DEMONHUNTER_3": {
        "collapsing_star": 1221150, "eradicate": 1225826, "hungering_slash": 1239123,
        "pierce_the_veil": 1245483, "predators_wake": 1259431, "reapers_toll": 1245470,
    },
    # eclipse 1233346 (Solar Eclipse): taught by passive talent 1239669 via SpellLearnSpell,
    # so no trait row reaches it; Lunar Eclipse 1233272 is its EffectAura=332 override
    # (aura 1233353), shares charge category 2394 - CSV-grounded 12.1.0.69875, 2026-10-04.
    "DRUID_1": {"eclipse": 1233346, "full_moon": 274283, "half_moon": 274282, "stellar_flare": 202347, "warrior_of_elune": 202425},
    # wild_guardian: the Guardian tree exposes only PASSIVE "Wild Guardian" nodes; the castable
    # button is the actionbar-override target (SpellEffect EffectAura=332) 1269658 - CSV-grounded 2026-09-08.
    # None blocks the class-wide fallback handing Guardian Feral's Incarnation (102543)
    # through the shared `bs_inc` burst alias.
    "DRUID_3": {"pulverize": 80313, "thrash_bear": 77758, "swipe_bear": 213771, "wild_guardian": 1269658,
                "incarnation_avatar_of_ashamane": None},
    # Circle of the Wild (474530) gives Restoration a cat-form filler list; the FORMS guard
    # makes every _cat token curated-only and this key was missing.
    "DRUID_4": {"swipe_cat": 106785},
    "HUNTER_1": {"bloodshed": 321530, "call_of_the_wild": 359844, "multishot": 2643},
    "HUNTER_3": {"butchery": 212436, "coordinated_assault": 360952, "flanking_strike": 269751,
                 "mongoose_bite": 259387, "raptor_bite": 186270, "spearhead": 360966},
    # Hero-subtree abilities the 69214 trait-tree export can't reach (same export-join
    # gap as DEMONHUNTER_3): CSV name+castability grounded, passives excluded, each id
    # cross-confirmed against Data/SpellArchetypes.lua (independent generator) - 2026-08-16.
    "EVOKER_1": {"azure_sweep": 1265872, "unbound_flame": 1292321},
    # Healer pins (local, CSV-grounded at 12.1.0.69875, 2026-10-04). Proc AURAS for stack gates
    # are not in the resolver universe (their talent nodes are passive), so they are named here:
    # essence_burst 369299 = Preservation's buff ("Echo, Emerald Blossom, or Disintegrate";
    # Devastation's is 359618), divine_guidance 460822 = the Lightsmith Consecration aura.
    # crusader_strike 1279187: Holy's Shock talent overrides 35395, so the only Crusader Strike
    # Holy can press is Avenging Crusader's EffectAura=332 replacement. void_blast 450215: aura
    # 450404's Smite override for Discipline (450983 is Shadow's Mind Blast one, PRIEST_3).
    "EVOKER_2": {"essence_burst": 369299},
    "PALADIN_1": {"divine_guidance": 460822, "crusader_strike": 1279187},
    "PRIEST_1": {"void_blast": 450215},
    "MAGE_1": {"prismatic_bolt": 1295924},
    "MAGE_2": {"phoenix_flames": 257541},
    "MAGE_3": {"glacial_spike": 199786},
    # empty_the_cellar: TWO Monk-family candidates (1262765 / 1263438), one per hero tree.
    # 1262765 is the cross-validated damage cast (SpellArchetypes hit); 1263438 never
    # surfaces there (non-damage aura twin). Same hero-tree ambiguity as SHAMAN_2
    # ascendance; revisit if the Shado-Pan build misbehaves in game.
    "MONK_1": {"empty_the_cellar": 1262765},
    # teachings_of_the_monastery 202090 / jade_empowerment 467317: the stacking buff auras
    # (Blizzard's own Mistweaver rules name these ids); the talent nodes are passive.
    "MONK_2": {"invoke_chiji": 325197, "teachings_of_the_monastery": 202090, "jade_empowerment": 467317},
    # zenith 1249625 (Midnight WW cooldown, 2 charges @ 90s; single-entry node in
    # the parallel Monk tree the universe walk misses) - CSV-grounded 2026-08-02.
    "MONK_3": {"zenith": 1249625},
    # ascendance: the shared-class-tree name walk picks Elemental's 114050 inside
    # the Enhancement universe; the Enh cast is 114051 - CSV-grounded 2026-08-02.
    "SHAMAN_2": {"ascendance": 114051},
    "PALADIN_2": {"holy_armaments": 432459},
    "PALADIN_3": {"divine_hammer": 198034, "final_reckoning": 343721,
                  "justicars_vengeance": 215661, "templar_strike": 407480},
    # devouring_plague 369128 (a valid DP record), void_bolt 205448 confirmed; void_eruption
    # left as residue (228360/228361 byte-identical in every CSV column - no signal to pick;
    # the voidform burst anchor resolves through dark_ascension instead, one is enough).
    # mind_flay_insanity: override target of aura 391401 (EffectAura=332), whose owner sits
    # in an export-gapped hero node so the automatic override hop never fires.
    "PRIEST_3": {"devouring_plague": 369128, "mindbender": 123040, "void_bolt": 205448,
                 "mind_flay_insanity": 391403, "void_blast": 450983,
                 "void_volley": 1242173, "dark_ascension": 391109},
    "ROGUE_2": {"coup_de_grace": 441776},
    "ROGUE_3": {"coup_de_grace": 441776, "rupture": 1943, "shuriken_tornado": 277925, "symbols_of_death": 212283},
    "WARLOCK_1": {"malefic_grasp": 1261153},
    "WARLOCK_2": {"infernal_bolt": 434506, "ruination": 434635},
    "WARLOCK_3": {"infernal_bolt": 434506, "ruination": 434635},
    # champions_leap: core Colossus rotational damage (unconditional APL slot beside
    # champions_spear), NOT the movement gap-closer - that is Charge/Heroic Leap in
    # CLASS_GAPCLOSER_DEFAULTS. Sole SpellName match, family 4, not passive.
    "WARRIOR_3": {"champions_leap": 1271985},
    # crusade left as residue: the only confident candidate (231895) is the Avenging Wrath
    # record, not a distinct Crusade cast - avoid emitting a wrong id.
}


# --- parse -------------------------------------------------------------------
def parse_apl(text):
    """list_name -> [ (token, mods_dict) ] in file order."""
    lists = {}
    for line in text.splitlines():
        line = line.strip()
        m = re.match(r'^actions(?:\.(\w+))?\+?=/?(.+)$', line)
        if not m:
            continue
        lname = m.group(1) or "main"
        parts = m.group(2).split(",")
        mods = {}
        for p in parts[1:]:
            if "=" in p:
                k, v = p.split("=", 1)
                mods[k.strip()] = v.strip()
        lists.setdefault(lname, []).append((parts[0].strip(), mods))
    return lists


# --- gate classification -----------------------------------------------------
def _split_top(expr, sep):
    """Split on `sep`, but only outside parentheses."""
    parts, depth, cur = [], 0, ""
    for ch in expr:
        depth += (ch == "(") - (ch == ")")
        if ch == sep and depth == 0:
            parts.append(cur); cur = ""
        else:
            cur += ch
    parts.append(cur)
    return [p.strip() for p in parts if p.strip()]


def split_and(expr):
    return _split_top(expr, "&")


def split_or(expr):
    """Top-level alternatives. `&` binds tighter than `|`, so this splits first."""
    return _split_top(expr, "|")


def has_top_level_or(expr):
    return len(split_or(expr)) > 1


# Discrete (countable) class resources only - see classify_atom for why continuous ones stay
# delegated. `soul_shards`/`runes` plural forms normalize to the singular token the runtime uses.
# `.deficit` (max - current) is how APLs express pooling - "don't spend while
# regeneration would be wasted". Countable resources get it for free: the runtime
# reads current AND max as plain numbers, so it is plain arithmetic there.
_RESOURCE_ATOM = re.compile(
    r'(combo_points|holy_power|chi|soul_shards?|runes?|essence|arcane_charges)'
    r'(\.deficit)?\s*(>=|<=|>|<|=|!=)\s*(\d+)')

# Continuous (bar-fill) resources. Ordered comparisons only - see classify_atom.
# `.pct` marks a value that is ALREADY a percentage (runtime skips its
# absolute->percent conversion); `.deficit` restates the threshold as max-N and
# flips the comparison, both handled at runtime where the maximum is readable.
_CONT_RESOURCE_ATOM = re.compile(
    r'(energy|rage|mana|astral_power|fury|runic_power|maelstrom|insanity|focus|pain)'
    r'(\.pct|\.deficit)?\s*(>=|<=|>|<)\s*(\d+)')


# STEALTH. The game answers "am I stealthed" plainly (IsStealthed: Stealth, Vanish, Shadow
# Dance, Subterfuge, Prowl, Shadowmeld), so SimC's stealth conditions are evaluable instead of
# delegated. They reach the lists two ways: the `stealthed.rogue` family directly, and a
# spec-defined VARIABLE that is nothing but a disjunction of stealth states (Subtlety:
# `variable.stealth = buff.shadow_dance.up|buff.stealth.up|buff.vanish.up`), which the lines
# then reference. Set per spec by main() before classification; a variable with ANY
# non-stealth leaf is not in it and keeps delegating.
_STEALTH_LEAF = re.compile(
    r'!?(?:stealthed\.\w+|buff\.(?:stealth|vanish|shadow_dance|subterfuge|prowl|shadowmeld)\.up)')
STEALTH_VARS = set()


def stealth_vars(varmap):
    out = set()
    for name, value in varmap.items():
        leaves = [l.strip().strip("()") for l in value.split("|")]
        if leaves and all(_STEALTH_LEAF.fullmatch(l) and not l.startswith("!") for l in leaves):
            out.add(name)
    return out


def classify_atom(atom, resolve):
    """(gate|None, delegated_bool). Target-count atoms are handled by the tier split,
    so they neither gate nor delegate here."""
    neg = atom.startswith("!")
    a = atom.lstrip("!")
    if "|" in a or "(" in a:
        return None, True  # compound / OR -> conservatively delegate
    # fullmatch, not match: a PREFIX match swallows the atom's comparison tail, so
    # `cooldown.x.remains>10` would emit a bare readiness gate (the opposite of what the
    # line asks) and `buff.x.react<2` ("not capped") an is-up gate. Anchored, any atom
    # carrying a tail falls through to delegation - the fail-safe direction. The newer
    # handlers below already do this (stack anchors with $, the resource pair uses
    # fullmatch); these three predate that and were missed.
    m = re.fullmatch(r'stealthed\.\w+|variable\.(\w+)', a)
    if m and (m.group(1) is None or m.group(1) in STEALTH_VARS):
        return {"t": "stealth", "neg": neg}, False
    m = re.fullmatch(r'cooldown\.(\w+)\.(ready|up|remains)', a)
    if m:
        # Name the spell. Without an id this was a gate saying only "some cooldown",
        # which the runtime could not evaluate and which made two different cooldowns
        # in one condition indistinguishable. An unresolved token delegates, as ever.
        sid = resolve(m.group(1))
        if not sid:
            return None, True
        # `remains` is truthy while time is LEFT, so it asks the opposite question to
        # `ready`/`up`. Both collapse into one gate, the sense carried in `neg`: set,
        # the entry wants the cooldown RUNNING. Neither was distinguished before, so a
        # line wanting a cooldown up and one wanting it down compiled identically.
        want_running = (m.group(2) == "remains")
        if neg:
            want_running = not want_running
        return {"t": "cd", "id": sid, "neg": want_running}, False
    m = re.fullmatch(r'dot\.(\w+)\.(refreshable|ticking|remains)', a)
    if m:
        did = resolve(m.group(1))
        if did:
            return {"t": "dot", "id": did}, False
        return None, True  # unknown dot -> can't evaluate -> delegate
    m = re.fullmatch(r'buff\.(\w+)\.(up|react|down)', a)
    if m:
        buff, suf = m.group(1), m.group(2)
        bid = resolve(buff)
        if bid:
            return {"t": "buff", "id": bid, "neg": neg or suf == "down"}, False
        return None, True  # unknown buff -> can't evaluate -> delegate
    # Aura STACK counts. The count itself is secret, but the engine renders an
    # application count ONLY at or above a minimum the caller names
    # (C_UnitAuras.GetAuraApplicationDisplayCount), so "is it at least N" is
    # answerable without reading it - and every comparison SimC uses reduces to one
    # or two of those questions. Unlike the power gates, `=` is expressible here
    # (>=n and not >=n+1), so it is NOT delegated.
    # `debuff.` is the TARGET's aura, `buff.` the player's - hence `tgt`.
    m = re.match(r'(buff|debuff)\.(\w+)\.stack\s*(>=|<=|>|<|=)\s*(\d+)$', a)
    if m and not neg:
        sid = resolve(m.group(2))
        if sid:
            return {"t": "stack", "id": sid, "op": m.group(3), "n": int(m.group(4)),
                    "tgt": m.group(1) == "debuff"}, False
        return None, True  # unknown aura -> can't evaluate -> delegate
    if re.match(r'(buff|debuff)\.\w+\.(remains|stack)', a):
        # Remaining DURATION is genuinely secret. A stack atom only lands here when
        # it was negated or its aura token did not resolve.
        return None, True
    # Execute WITH its percentage. SimC's APLs are the only place per-spell execute
    # thresholds exist (DB2 has no health-threshold column), and the runtime can now
    # test a target-health threshold directly - so keep the number instead of
    # collapsing every execute line into one shared "execute phase" flag.
    m = re.match(r'target\.health\.pct\s*(>=|<=|>|<)\s*(\d+)', a)
    if m and not neg:
        return {"t": "execute", "op": m.group(1), "pct": int(m.group(2))}, False
    if re.match(r'(target\.health\.pct|target\.time_to_die)', a):
        return {"t": "execute", "neg": neg}, False
    # Player health, which defensive APL lines lean on.
    m = re.match(r'health\.pct\s*(>=|<=|>|<)\s*(\d+)', a)
    if m and not neg:
        return {"t": "health", "op": m.group(1), "pct": int(m.group(2))}, False
    if re.match(r'(spell_targets|active_enemies|desired_targets)', a):
        return None, False  # target count -> handled by the tier split
    if re.match(r'(talent|hero_tree|runeforge|set_bonus|equipped)\.', a):
        # Not a combat gate: build_of lifts talent / hero_tree into `b`; gear atoms are ignored.
        return None, False
    if re.match(r'(refreshable|ticking)$', a):
        return {"t": "dot", "own": True}, False
    # DISCRETE class resources (combo points, holy power, chi, shards, runes, essence, arcane
    # charges) are readable at runtime WITHOUT a secret (BlizzardAPI.GetClassResourcePoints:
    # UnitPower where the client flags the type never secret, else the per-point state of
    # Blizzard's own resource bar). So these become real gates instead of delegating.
    # CONTINUOUS resources (energy, rage, mana, astral_power...) are bar-fill, not points, so
    # there is nothing plain to COUNT - but a THRESHOLD is testable engine-side, which is all
    # these comparisons need. Emitted as "power", distinct from the countable "resource" gates,
    # because the runtime evaluates them differently: SimC states them in ABSOLUTE units and the
    # gate takes a percentage, so the runtime converts through UnitPowerMax (plain, read live
    # because talents move maximums). Ordered comparisons only - = and != cannot be expressed by
    # a threshold - and a negated form is left to delegation rather than risking an inverted gate.
    m = _RESOURCE_ATOM.fullmatch(a)
    if m and not neg:
        res = {"soul_shards": "soul_shard", "runes": "rune"}.get(m.group(1), m.group(1))
        return {"t": "resource", "res": res, "op": m.group(3), "n": int(m.group(4)),
                "deficit": bool(m.group(2))}, False
    m = _CONT_RESOURCE_ATOM.fullmatch(a)
    if m and not neg:
        suffix = m.group(2) or ""
        return {"t": "power", "res": m.group(1), "op": m.group(3),
                "n": int(m.group(4)), "ispct": suffix == ".pct",
                "deficit": suffix == ".deficit"}, False
    # The LAST cast. The player's own casts are plain in combat (measured), so "right after
    # X" (`prev_gcd.1.x`, or `prev.x` counting off-GCD casts too) is a real gate. Windwalker's
    # `combo_strike` is the same question about the spell itself: its mastery wants no
    # ability twice in a row. Older casts (`prev_gcd.2.x`) are not tracked: delegate.
    m = re.fullmatch(r'prev_gcd\.1\.(\w+)|prev\.(\w+)', a)
    if m:
        sid = resolve(m.group(1) or m.group(2))
        if not sid:
            return None, True
        return {"t": "prev", "id": sid, "gcd": m.group(1) is not None, "neg": neg}, False
    if a == "combo_strike":
        return {"t": "prev", "own": True, "gcd": True, "neg": not neg}, False
    return None, True  # time / older prev_gcd / variable / compound -> delegate


# Brackets used to end a condition's life. `classify_atom` delegates anything holding a
# `(` or a `|`, and `classify_if` delegates a whole line whose top level is a disjunction,
# so a condition every part of which we can read was thrown away for its shape alone. A
# compound becomes a nested GROUP instead, and the runtime walks it.
#
# The rule for a group is all-or-nothing: one member we cannot read makes the whole group
# unreadable, and the line delegates exactly as before. That includes a member that needs
# no gate of its own - a talent or a target count - because inside an OR such a member is a
# live ALTERNATIVE, and dropping it would state a condition stricter than the source.
MAX_GROUP_DEPTH = 4


def group_member_ok(g):
    """Mirrors what the runtime can actually decide. A gate the runtime has no evaluator
    for is harmless at the top of a flat list, where it simply never blocks, but inside a
    group it is poison: the group's verdict would rest on members we cannot tell apart.
    So a member about a spell or aura must name it: without an id, an OR of two different
    cooldowns would be two identical members claiming to mean something."""
    t = g.get("t")
    if t in ("any", "all"):
        return all(group_member_ok(x) for x in g["g"])
    if t == "stealth":
        return True
    if t in ("buff", "cd"):
        return bool(g.get("id"))
    if t == "prev":
        return bool(g.get("id") or g.get("own"))
    if t in ("resource", "power"):
        return bool(g.get("res") and g.get("op") and g.get("n") is not None)
    if t in ("execute", "health"):
        return bool(g.get("op") and g.get("pct") is not None)
    if t == "stack":
        return bool(g.get("id") and g.get("op") and g.get("n") is not None)
    return False          # dot, anything new: no evaluator, so no opinion


def classify_group(kind, parts, resolve, depth):
    out = []
    for part in parts:
        gate, delegated = classify_expr(part, resolve, depth + 1)
        if delegated or gate is None or not group_member_ok(gate):
            return None, True
        out.append(gate)
    if len(out) == 1:
        return out[0], False        # a pointless bracket, not a group
    return {"t": kind, "g": out}, False


def classify_expr(expr, resolve, depth=0):
    """(gate|None, delegated) for an expression of any shape, nesting as needed."""
    expr = _strip_parens(expr.strip())
    if not expr:
        return None, False
    if depth >= MAX_GROUP_DEPTH:
        return None, True
    alts = split_or(expr)
    if len(alts) > 1:
        return classify_group("any", alts, resolve, depth)
    atoms = split_and(expr)
    if len(atoms) > 1:
        return classify_group("all", atoms, resolve, depth)
    return classify_atom(expr, resolve)


def classify_if(expr, resolve):
    # SimC binds `&` tighter than `|`, so a depth-0 `|` makes the WHOLE expression a
    # disjunction and the atoms either side of it are ALTERNATIVES. split_and would hand
    # back atoms from opposite branches and we would emit them as jointly required - a
    # condition the source never states. It becomes one `any` group instead, or delegates
    # when a member cannot be read. A `|` inside parens is a different shape: `(a|b)&c`
    # really does require c, and the bracket becomes a group beside it.
    if has_top_level_or(expr):
        gate, delegated = classify_expr(expr, resolve)
        if gate and not delegated:
            return [gate], False
        return [], True
    gates, delegated = [], False
    for atom in split_and(expr):
        g, d = classify_expr(atom, resolve)
        if g:
            gates.append(g)
        delegated = delegated or d
    return gates, delegated


# --- build conditions ----------------------------------------------------------
# `talent.X` and `hero_tree.X` do not change in combat: they say which BUILD a line is
# for. They used to read as always true, so lines for talents the player did not take
# still ranked, and a spec's two hero-tree branches merged into one list. Each priority
# line now carries the build it needs (`b`), and the runtime keeps only the lines the
# player's build satisfies before ranking (RotationImport). Only top-level AND atoms are
# lifted: a build atom inside an alternative (`talent.x|buff.y.up`) stays as it was.
BUILD = {"talent": None, "hero": None}     # set per spec in main()
_BUILD_ATOM = re.compile(r'(!?)(talent|hero_tree)\.(\w+)(?:\.enabled)?$')


def build_atom(atom, depth=0):
    """One build condition {k, id, neg} for an atom, or None. A variable that is exactly
    one build atom (`variable.is_x = hero_tree.x`) is seen through, once."""
    atom = atom.strip()
    m = _BUILD_ATOM.fullmatch(atom)
    if m:
        kind = "talent" if m.group(2) == "talent" else "hero"
        resolve = BUILD.get(kind)
        sid = resolve and resolve(m.group(3))
        if not sid:
            return None
        # One id, or (a talent name several specs share) any of several.
        key = ("id", sid[0]) if isinstance(sid, list) and len(sid) == 1 else               (("ids", tuple(sid)) if isinstance(sid, list) else ("id", sid))
        return {"k": kind, key[0]: key[1], "neg": m.group(1) == "!"}
    m = re.fullmatch(r'(!?)variable\.(\w+)', atom)
    if m and depth == 0 and m.group(2) in VARMAP:
        inner = build_atom(VARMAP[m.group(2)], depth + 1)
        if inner and m.group(1) == "!":
            inner = dict(inner, neg=not inner["neg"])
        return inner
    return None


def build_of(cond):
    """(build conditions, pure): the resolvable build atoms among cond's top-level AND
    terms, and whether cond is NOTHING BUT one such atom (a whole branch for one build)."""
    if not cond or has_top_level_or(cond):
        return [], False
    atoms = split_and(cond)
    out = [b for b in (build_atom(a) for a in atoms) if b]
    return out, (len(atoms) == 1 and len(out) == 1)


def add_build(base, more):
    """base AND more, deduped; None when they contradict (talent x and not talent x)."""
    out = list(base)
    for b in more:
        if dict(b, neg=not b["neg"]) in out:
            return None
        if b not in out:
            out.append(b)
    return out


# --- tier / context ----------------------------------------------------------
_COUNT_TOKEN = re.compile(r'(?:active_enemies|spell_targets(?:\.\w+)?|desired_targets)')
# The threshold is not always a literal. Subtlety's Black Powder asks for
# `variable.targets>=(3-talent.potent_powder)`, so a digit-only pattern never matched it and
# the area finisher stayed in the single-target list at every tier.
_COUNT_ATOM = re.compile(_COUNT_TOKEN.pattern + r'\s*(>=|>|=|<=|<|!=)\s*(\S+)')
_ARITH = re.compile(r'^[\d\s+*/().-]+$')
_RHS_NAME = re.compile(r'[a-z_]+(?:\.[\w.]+)*')


def _thresholds(rhs):
    """Every value the right side of a count comparison can take, or None when it cannot be
    pinned down. Talent-scaled thresholds are real, so the atom only rules a tier out when it
    fails for EVERY value the threshold could hold - each talent is tried both ways."""
    if _COUNT_TOKEN.search(rhs):
        return None  # a count on both sides is not a threshold
    names = sorted(set(_RHS_NAME.findall(rhs)), key=len, reverse=True)
    if len(names) > 3:
        return None
    out = set()
    for bits in itertools.product((0, 1), repeat=len(names)):
        expr = rhs
        for name, bit in zip(names, bits):
            expr = expr.replace(name, str(bit))
        if not _ARITH.fullmatch(expr):
            return None
        try:
            out.add(int(eval(expr, {"__builtins__": {}})))  # arithmetic only, checked above
        except (SyntaxError, ZeroDivisionError, ValueError, TypeError):
            return None
    return out or None


def _count_ok(op, n, k):
    return {">=": k >= n, ">": k > n, "=": k == n,
            "<=": k <= n, "<": k < n, "!=": k != n}[op]


# A spec may never write a target count where the tier split can see it. It can alias the
# count (Subtlety: `variable.targets = spell_targets.shuriken_storm`, then every line reads
# `variable.targets>1`) or alias a whole comparison (`variable.aoe = spell_targets>=3`,
# then `if=variable.aoe`). Either way the count belongs to the referencing line, so it is
# substituted back in before the count is read. Set per spec by main(), like STEALTH_VARS.
VARMAP = {}
_VAR_REF = re.compile(r'variable\.(\w+)')


def expand_counts(expr, depth=3):
    """Inline variable definitions. Parenthesised so the substituted value
    keeps its own precedence inside the referencing condition."""
    if depth <= 0 or "variable." not in expr:
        return expr
    def sub(m):
        v = VARMAP.get(m.group(1))
        if not v:
            return m.group(0)
        v = expand_counts(v, depth - 1)
        # A bare alias goes in unwrapped: the comparison it is half of lives on the
        # referencing line (`variable.targets>1`), and parens would hide it.
        return v if _COUNT_TOKEN.fullmatch(v) else "(" + v + ")"
    return _VAR_REF.sub(sub, expr)


def _strip_parens(expr):
    """Drop one wrapping pair, but only when it really wraps the whole expression -
    `(A)&(B)` opens and closes too, and must not lose its top-level `&`."""
    while expr.startswith("(") and expr.endswith(")"):
        depth = 0
        for i, ch in enumerate(expr):
            depth += (ch == "(") - (ch == ")")
            if depth == 0 and i < len(expr) - 1:
                return expr
        expr = expr[1:-1].strip()
    return expr


def count_fails(expr, k, expanded=False):
    """True when the target count ALONE proves `expr` false at k enemies. Every other
    kind of term has no opinion, so a condition is only ruled out when no talent, buff or
    resource state could rescue it. That is the one question both callers ask: a call
    whose gate is ruled out is not walked, and an entry whose own if= is ruled out does
    not belong on this tier (an area spender must not leak into the single-target list)."""
    if not expanded:
        expr = expand_counts(expr)
    expr = _strip_parens(expr.strip())
    if not expr:
        return False
    alts = split_or(expr)
    if len(alts) > 1:
        return all(count_fails(a, k, True) for a in alts)   # every branch ruled out
    atoms = split_and(expr)
    if len(atoms) > 1:
        return any(count_fails(a, k, True) for a in atoms)  # one necessary term ruled out
    atom = atoms[0]
    if atom.startswith("!"):
        return False  # a negated count is satisfied by the tiers the bare one excludes
    m = _COUNT_ATOM.fullmatch(atom)
    if not m:
        return False
    ns = _thresholds(m.group(2))
    return bool(ns) and all(not _count_ok(m.group(1), n, k) for n in ns)


# --- scripted encounter events -----------------------------------------------
# `raid_event.*` describes add waves, pulls and movement that a SIMULATION schedules. In a
# real fight nothing schedules them, so every term resolves the way SimC itself resolves it
# with no events configured: nothing exists, nothing is running, and the next one never
# arrives. Left in place they are unreadable, which delegated whole lines that are otherwise
# perfectly evaluable - upstream put `raid_event.adds.in>=60` on three Enhancement
# cooldowns and cost them their ordering. Folded out, the rest of the condition survives.
_RAID_NEVER = 100000
_RAID_BARE = re.compile(r'raid_event\.\w+\.(\w+)$')
_RAID_CMP = re.compile(r'raid_event\.\w+\.(\w+)\s*(>=|<=|>|<|=|!=)\s*(\d+)$')


def _raid_atom(atom):
    """True/False for a term about scripted events, or None when the shape is unfamiliar."""
    m = _RAID_CMP.fullmatch(atom)
    if m:
        v = _RAID_NEVER if m.group(1) == "in" else 0
        return _count_ok(m.group(2), int(m.group(3)), v)
    m = _RAID_BARE.fullmatch(atom)
    if m:
        return m.group(1) == "in"   # only "time until the next one" is non-zero
    return None


def fold_raid_events(expr):
    """The expression with its scripted-event terms resolved away. True when what is left
    always holds, False when it never does, otherwise the reduced expression."""
    expr = _strip_parens(expr.strip())
    if not expr:
        return True
    alts = split_or(expr)
    if len(alts) > 1:
        kept = []
        for a in alts:
            r = fold_raid_events(a)
            if r is True:
                return True
            if r is not False:
                kept.append(r)
        return "|".join(kept) if kept else False
    atoms = split_and(expr)
    if len(atoms) > 1:
        kept = []
        for a in atoms:
            r = fold_raid_events(a)
            if r is False:
                return False
            if r is not True:
                kept.append("(%s)" % r if has_top_level_or(r) else r)
        return "&".join(kept) if kept else True
    atom = atoms[0]
    if "raid_event." not in atom:
        return atom
    if atom.startswith("!"):
        r = fold_raid_events(atom.lstrip("!"))
        return (not r) if isinstance(r, bool) else atom
    r = _raid_atom(atom)
    return atom if r is None else r


def drop_raid_events(lists):
    """Fold scripted-event terms out of every condition, and drop the lines that only ever
    fire for one - a cooldown held back for an add wave that is never coming."""
    out = {}
    for name, entries in lists.items():
        kept = []
        for token, mods in entries:
            for key in ("if", "value"):
                if "raid_event." not in mods.get(key, ""):
                    continue
                r = fold_raid_events(mods[key])
                mods = dict(mods)
                if key == "value":
                    mods[key] = {True: "1", False: "0"}.get(r, r)
                elif r is True:
                    mods.pop("if")          # nothing left to test
                elif r is False:
                    mods = None             # the line only ever fired for the event
                    break
                else:
                    mods[key] = r
            if mods is not None:
                kept.append((token, mods))
        out[name] = kept
    return out


# --- flatten -----------------------------------------------------------------
def bind_own(g, sid):
    """A gate about the entry's OWN spell (`refreshable`, `combo_strike`) names it, at any
    depth: an own gate nested in a group was left without a subject."""
    if g.get("g"):
        return dict(g, g=[bind_own(x, sid) for x in g["g"]])
    if g.get("own"):
        g = {k: v for k, v in g.items() if k != "own"}
        g["id"] = sid
    return g


def make_entry(token, mods, resolve, unresolved, k, build=()):
    if token in SKIP or token.startswith("variable"):
        return None
    if count_fails(mods.get("if", ""), k):
        return None  # entry-level target-count gate excludes it at this tier
    sid = resolve(token)
    if not sid:
        unresolved.add(token)
        return None
    gates, delegated = classify_if(mods.get("if", ""), resolve)
    tif = mods.get("target_if", "")
    if re.search(r'(?:^|[:&|(])\s*!?(refreshable|ticking)\b', tif) or ("dot.%s." % token) in tif:
        gates.append({"t": "dot", "own": True})
    if "max_energy" in mods:
        delegated = True
    uniq = []
    for g in gates:
        g = bind_own(g, sid)
        if g not in uniq:
            uniq.append(g)
    e = {"id": sid, "token": token, "gates": uniq, "delegated": delegated, "b": list(build)}
    # Release tier for an EMPOWERED cast (`consumption,empower_to=1`). Deliberately NOT a
    # gate: it never decides WHETHER to press, only how long to hold before letting go, so
    # nothing in the runtime evaluator should ever test it. Carried as plain data for the
    # icon to show.
    emp = mods.get("empower_to", "")
    if emp.isdigit() and int(emp) > 0:
        e["empower"] = int(emp)
    return e


def build_varmap(lists):
    """name -> value expression, for `actions=variable,name=X,value=...` definitions
    (used to see through a call guarded by `variable.X` to what X actually tests)."""
    vm = {}
    for lst in lists.values():
        for token, mods in lst:
            if token == "variable" and mods.get("name") and "value" in mods:
                vm.setdefault(mods["name"], mods["value"])
    return vm


_PHASE_LEAF = re.compile(r'^(time|fight_remains|gcd|prev_gcd|prev)\b')


def phase_gate(cond):
    """True when a condition only holds in a narrow fight-PHASE window (opener/ender):
    every leaf across its & and | is a time/fight_remains/gcd/prev term, with no combat
    state. Such a line (`arcane_barrage,if=fight_remains<2`) must not define a spell's
    steady-state priority rank - it is deferred below the normal-condition entries."""
    atoms = split_and(cond)
    if not atoms:
        return False
    for a in atoms:
        for leaf in a.lstrip("!").split("|"):
            leaf = leaf.strip().strip("()").lstrip("!")
            if leaf and not _PHASE_LEAF.match(leaf):
                return False
    return True


def branch_defer(cond, varmap):
    """True when a call POSITIVELY requires a tier SET BONUS (directly, or via a variable
    that expands to one). Set bonuses are transient tier gear, so a set-bonus-specific list
    must not out-rank the base rotation - defer it so the base list defines ranks and the
    set-bonus-only extras append after. A NEGATED set-bonus (`!variable.X` / `!set_bonus`)
    is the default no-set branch and must keep ranking, so only positive references defer."""
    for m in re.finditer(r'(!?)(?:variable\.(\w+)|set_bonus\.\w+)', cond):
        neg, var = m.group(1) == "!", m.group(2)
        has_set = ("set_bonus" in varmap.get(var, "")) if var else True
        if has_set and not neg:
            return True
    return False


def flatten(lists, k, resolve, unresolved, varmap):
    """Priority list for k enemies: walk the call graph from `main`. Each entry is tagged
    with a defer level - 0 for normal steady-state priority, 1 for phase-gated (opener/
    ender) lines and set-bonus branch lists - then ordered defer-0 first (stable by walk
    order), deduped first-wins. A list reached at a lower defer than before is re-walked so
    a shared sub-list (cooldowns / pre_cd) keeps its real rank even if a deferred branch
    reached it first."""
    occ, visited, seq = [], {}, [0]

    def walk(name, defer, build):
        key = (name, tuple(sorted(str(sorted(b.items())) for b in build)))
        if visited.get(key, 99) <= defer:
            return
        visited[key] = defer
        for token, mods in lists.get(name, []):
            cond = mods.get("if", "")
            need, pure = build_of(cond)
            line_build = add_build(build, need)
            if line_build is None:
                continue                       # this build can never reach the line
            if token in ("call_action_list", "run_action_list"):
                target = mods.get("name")
                if target and not count_fails(cond, k):
                    child = 1 if (defer or phase_gate(cond) or branch_defer(cond, varmap)) else 0
                    walk(target, child, line_build)
                # run_action_list never returns: the build it is for never reaches the
                # lines after it (`run_action_list,name=deathbringer,if=hero_tree.deathbringer`).
                if token == "run_action_list" and pure:
                    build = add_build(build, [dict(need[0], neg=not need[0]["neg"])])
                    if build is None:
                        return
            else:
                e = make_entry(token, mods, resolve, unresolved, k, line_build)
                if e:
                    d = 1 if (defer or phase_gate(cond)) else 0
                    occ.append((d, seq[0], e))
                    seq[0] += 1

    walk("main", 0, [])
    occ.sort(key=lambda x: (x[0], x[1]))   # defer-0 first, stable within a defer class
    # A line identical to an earlier one for the same spell, needing at least that line's
    # build, changes nothing: the earlier one applies whenever it does, so it is never
    # first, and merging an identical line is a no-op. Dropped to keep the data small.
    out, earlier = [], {}
    for _d, _s, e in occ:
        content = entry_sig(dict(e, b=()))
        need = {build_lua(x) for x in e["b"]}
        if any(c == content and have <= need for c, have in earlier.get(e["id"], ())):
            continue
        earlier.setdefault(e["id"], []).append((content, need))
        out.append(e)
    return out


def merge(occurrences, holds=lambda b: True):
    """Every priority line the build satisfies -> one entry per spell, ranked by its FIRST
    such line. The runtime runs this same merge per build (RotationImport.Resolve); keep
    the two in step - tools/test_simc_build.py compares them on the shipped data."""
    out, seen = [], {}
    for e in occurrences:
        if not holds(e["b"]):
            continue
        kept = seen.get(e["id"])
        if kept is None:
            kept = dict(e, gates=list(e["gates"]))
            seen[e["id"]] = kept
            out.append(kept)
            continue
        # A stealth gate SINKS the entry at runtime, so first-wins is not good enough for it:
        # Assassination lists Ambush once under `stealthed.rogue` and again, lower down, with
        # no stealth condition at all (the Blindside proc). Keep the gate only while EVERY line
        # for the spell agrees on it.
        stealth = [g for g in kept["gates"] if g["t"] == "stealth"]
        if stealth and not any(g in e["gates"] for g in stealth):
            kept["gates"] = [g for g in kept["gates"] if g["t"] != "stealth"]
        # Same principle for every other gate, when the later line is one we read IN FULL
        # (not delegated): SimC casts the spell there without the first line's condition, so
        # that condition is not a requirement. First-wins shipped Summon Demonic Tyrant as
        # "exactly 5 shards" - its later line is unconditional - and it sat sunk all fight.
        # A delegated later line proves nothing (its own conditions are unknown), so the
        # first line's gates stand.
        if not e.get("delegated"):
            kept["gates"] = [g for g in kept["gates"] if g in e["gates"]]
        if kept.get("empower") != e.get("empower"):
            # Same spell, DIFFERENT release tier. SimC chooses between those lines on
            # conditions this generator could not classify - Eternity Surge picks its tier by
            # target count against TALENT-dependent thresholds (`active_enemies<=2+2*talent.
            # eternitys_span`), which _COUNT_ATOM cannot evaluate, so every tier survives to
            # here and first-wins would ship whichever came first as if it were the answer.
            # Drop the tier instead and show none: a wrong release tier is worse than no
            # advice, and the entry itself is still correct without it.
            kept.pop("empower", None)
    return out


# --- emit --------------------------------------------------------------------
# [spell id] = base aura seconds (SpellMisc.DurationIndex -> SpellDuration), filled in main().
# Player buffs are secret in combat, so the runtime times a buff window from the player's
# own cast of the gate's spell; this is the window's length.
AURA_SECS = {}


def load_aura_secs(bridge):
    idx = {int(r["ID"]): int(float(r["Duration"] or 0)) for r in bridge._rows("SpellDuration")}
    for r in bridge._rows("SpellMisc"):
        if (r.get("DifficultyID") or "0") != "0":
            continue
        ms = idx.get(int(r.get("DurationIndex") or 0), 0)
        if 0 < ms <= 120000:          # a window, not a permanent form/stance or an hour-long buff
            AURA_SECS[int(r["SpellID"])] = max(1, round(ms / 1000))


def gate_lua(g):
    parts = ['t="%s"' % g["t"]]
    # A group carries members instead of a subject: `g={...}` holds the nested gates and
    # the type says how to combine them ("any" = or, "all" = and).
    if g.get("g"):
        return '{t="%s",g={%s}}' % (g["t"], ",".join(gate_lua(x) for x in g["g"]))
    if g.get("id"):
        parts.append("id=%d" % g["id"])
    if g["t"] == "buff" and AURA_SECS.get(g.get("id")):
        parts.append("dur=%d" % AURA_SECS[g["id"]])
    if g.get("res"):
        parts.append('res="%s"' % g["res"])
    if g.get("op"):
        parts.append('op="%s"' % g["op"])
    if g.get("n") is not None:
        parts.append("n=%d" % g["n"])
    # Threshold percentage (execute / health gates). Distinct from `ispct`, which
    # only marks that a POWER gate's n is already a percentage - conflating the two
    # silently mis-converted mana.pct thresholds through UnitPowerMax.
    if g.get("pct") is not None:
        parts.append("pct=%d" % g["pct"])
    if g.get("ispct"):
        parts.append("ispct=true")
    if g.get("deficit"):
        parts.append("deficit=true")
    # `own` marks a gate about the entry's OWN spell (`refreshable`, `combo_strike`).
    # make_entry swaps it for the spell's id (bind_own), so shipped data never carries it;
    # it is still serialized so one that slips through shows, instead of a gate with no
    # subject at all.
    if g.get("own"):
        parts.append("own=true")
    # `tgt` marks a gate that asks about the TARGET rather than the player (a SimC
    # `debuff.` stack). Without it a target debuff would be probed on the player.
    if g.get("tgt"):
        parts.append("tgt=true")
    # `gcd` marks a last-cast gate that counts only casts on the global cooldown.
    if g.get("gcd"):
        parts.append("gcd=true")
    if g.get("neg"):
        parts.append("neg=true")
    return "{" + ",".join(parts) + "}"


def build_lua(b):
    # `k`, not `t`: a build condition is decided once per talent change, never per build of
    # the queue, and must not be mistaken for a gate the queue evaluates in combat.
    who = ("id=%d" % b["id"]) if "id" in b else ("ids={%s}" % ",".join(str(i) for i in b["ids"]))
    return '{k="%s",%s%s}' % (b["k"], who, ",neg=true" if b["neg"] else "")


def entry_lua(e):
    g = "{" + ",".join(gate_lua(x) for x in e["gates"]) + "}"
    d = ",delegated=true" if e["delegated"] else ""
    emp = ",empower=%d" % e["empower"] if e.get("empower") else ""
    b = ",b={%s}" % ",".join(build_lua(x) for x in e["b"]) if e.get("b") else ""
    return "      {id=%d,gates=%s%s%s%s},  -- %s" % (e["id"], g, d, emp, b, e["token"])


def entry_sig(e):
    # Signature taken off the CANONICAL serialization rather than a hand-listed key
    # tuple. The old list named six keys, so every key added since (pct, ispct,
    # deficit, own, tgt) was invisible to dedup and two entries differing only in
    # one of them collapsed into a single entry - a dropped rotation line, silently.
    # `empower` is an ENTRY key, not a gate key, so it has to be named here explicitly -
    # gate_lua never sees it, and without it a context list differing only by release tier
    # would compare equal to another and be dropped as a duplicate.
    return (e["id"], tuple(sorted(gate_lua(x) for x in e["gates"])), e["delegated"],
            e.get("empower"), tuple(build_lua(x) for x in e.get("b", ())))


def list_sig(lst):
    return tuple(entry_sig(e) for e in lst)


# --- burst anchors -----------------------------------------------------------
# SimC marks each spec's burst window EXPLICITLY: potions, on-use trinkets and
# external-buff requests (Power Infusion) are gated on the window buff
# (`potion,if=buff.X.up`, trinket-sync variables). Those anchor tokens, resolved
# to cast ids and filtered to real cooldowns, become the per-spec burst-cue
# trigger list (runtime priority: profile override -> this list -> SpellDB
# curated fallback).
# `=` as well as `+=/`: a sync line can OPEN its list (`actions.items=potion,...`).
SYNC_RE = re.compile(r"^actions(?:\.\w+)?(?:\+=/|=)(?:potion|use_items?|invoke_external_buff)\b"
                     r"|variable,name=[a-z_0-9]*(?:trinket|sync)")
ANCHOR_TOKEN_RE = re.compile(r"(?:buff|cooldown)\.([a-z_]+)\.(?:up|remains|react|ready)")
# Raid externals/utility that gate items but are not the spec's own burst CD,
# plus stealth openers (long CDs that gate opener lines, not burst windows).
ANCHOR_SKIP = set("""bloodlust heroism time_warp fury_of_the_aspects power_infusion potion
shadowmeld prowl stealth vanish""".split())
# Anchor buff token -> castable action token(s), where they differ (composite
# talent-choice tokens, buff granted by a differently-named cast).
BUFF2CAST = {
    "ca_inc":          ["celestial_alignment", "incarnation_chosen_of_elune"],
    "bs_inc":          ["berserk", "incarnation_avatar_of_ashamane", "incarnation_guardian_of_ursoc"],
    "voidform":        ["void_eruption", "dark_ascension"],
    "ebon_might_self": ["ebon_might"],
}
MIN_ANCHOR_CD_MS = 45_000  # ponytail: fixed floor keeps 30s mini-CDs (Tiger's Fury) out
MAX_ANCHORS = 4


def burst_anchors(text, resolve, cds, unresolved):
    counts = {}
    for line in text.splitlines():
        if not SYNC_RE.search(line):
            continue
        for t in ANCHOR_TOKEN_RE.findall(line):
            if t not in ANCHOR_SKIP:
                counts[t] = counts.get(t, 0) + 1
    out, seen = [], set()
    for t, _ in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0])):
        hit = False
        for cast in BUFF2CAST.get(t, [t]):
            sid = resolve(cast)
            if sid and sid not in seen and cds.get(sid, 0) >= MIN_ANCHOR_CD_MS:
                seen.add(sid)
                out.append((sid, cast))
                hit = True
        # Report anchors that resolve to nothing at all - a proc/pseudo buff
        # token is expected noise, but a top anchor going dark is worth eyes.
        if not hit and t in BUFF2CAST:
            unresolved.add(t + "(burst)")
        if len(out) >= MAX_ANCHORS:
            break
    return out[:MAX_ANCHORS]


def emit_spec(speckey, contexts):
    L = ['  ["%s"] = {' % speckey]
    b = contexts.get("burst")
    if b:
        L.append("    burst = {%s},  -- %s" % (
            ", ".join(str(sid) for sid, _ in b), " ".join(tok for _, tok in b)))
    for ctx in ("st", "cleave", "aoe"):
        lst = contexts.get(ctx)
        if not lst:
            continue
        L.append("    %s = {" % ctx)
        for e in lst:
            L.append(entry_lua(e))
        L.append("    },")
    L.append("  },")
    return "\n".join(L)


HEADER = [
    "-- SPDX-License-Identifier: GPL-3.0-or-later",
    "-- Copyright (C) 2024-2026 wealdly",
    "--",
    "-- JustAC: imported action-priority lists (per spec, per context) with per-entry",
    "-- gates. GENERATED by tools/gen_simc_rotations.py - do not edit by hand.",
    "--",
    "-- Orderings and conditions derive from SimulationCraft (GPL-3.0,",
    "-- https://github.com/simulationcraft/simc); the pinned source APLs live in",
    "-- tools/simc-apl/ as the corresponding source. Each entry keeps the SECRET-SAFE",
    "-- gates JustAC can evaluate in combat: cooldown readiness, buff windows, aura stack",
    "-- counts, stealth, target and player health thresholds, and both kinds of resource.",
    "-- `any` / `all` gates hold nested members, so a bracketed or alternative condition",
    "-- survives instead of being given up on. `delegated` marks a step whose condition",
    "-- also needs something we cannot read - a dot's remaining time above all - so it",
    "-- falls back to priority order and Blizzard's live pick. Used to REFINE the AC fixed",
    "-- queue, not replace it.",
    "--",
    "-- Each row is one priority LINE, not one spell: `b` names the talents / hero tree the",
    "-- line is for, and RotationImport merges the lines the player's build satisfies into",
    "-- one ranked entry per spell. A `prev` gate is the last cast (`gcd`: on the GCD).",
    "",
    'local RotationImport = LibStub("JustAC-RotationImport", true)',
    "if not RotationImport or not RotationImport.RegisterGated then return end",
    "",
    "RotationImport.RegisterGated({",
]


# --- spec resolution ---------------------------------------------------------
def spec_from_filename(name, bridge):
    """druid_feral -> ('DRUID', 'Feral', 'DRUID_2'). None if unmatched."""
    cls = None
    rest = None
    for c in CLASS_ID:
        pfx = c.lower()
        if name.startswith(pfx + "_"):
            cls, rest = c, name[len(pfx) + 1:]
            break
    if not cls:
        return None
    cid = str(CLASS_ID[cls])
    for sid, (c, nm) in bridge.SPEC.items():
        if c == cid and slug(nm) == rest:
            return cls, nm, "%s_%d" % (cls, bridge.SPEC_ORDER.get(sid, 0) + 1)
    return None


def _selftest():
    # cooldown gates name their spell, and `remains` is the opposite of `ready`
    assert classify_atom("cooldown.x.ready", lambda t: 9)[0] == {"t": "cd", "id": 9, "neg": False}
    assert classify_atom("cooldown.x.up", lambda t: 9)[0] == {"t": "cd", "id": 9, "neg": False}
    assert classify_atom("cooldown.x.remains", lambda t: 9)[0] == {"t": "cd", "id": 9, "neg": True}
    assert classify_atom("!cooldown.x.ready", lambda t: 9)[0] == {"t": "cd", "id": 9, "neg": True}
    assert classify_atom("!cooldown.x.remains", lambda t: 9)[0] == {"t": "cd", "id": 9, "neg": False}
    assert classify_atom("cooldown.x.ready", lambda t: None) == (None, True)
    # a tail is still a different question and still delegates
    assert classify_atom("cooldown.x.remains>10", lambda t: 9) == (None, True)
    # nested groups: readable throughout -> one gate; one unreadable member -> delegate
    def r(tok):
        return {"x": 101, "y": 202}.get(tok)
    g, d = classify_if("buff.x.up|buff.y.up", r)
    assert not d and g == [{"t": "any", "g": [{"t": "buff", "id": 101, "neg": False},
                                              {"t": "buff", "id": 202, "neg": False}]}], g
    g, d = classify_if("stealthed.rogue&(buff.x.up|buff.y.up)", r)
    assert not d and len(g) == 2 and g[1]["t"] == "any", g
    # the last cast: SimC's two forms, older casts delegate, and combo_strike is about itself
    assert classify_atom("prev_gcd.1.x", lambda t: 9)[0] == {"t": "prev", "id": 9, "gcd": True, "neg": False}
    assert classify_atom("!prev.x", lambda t: 9)[0] == {"t": "prev", "id": 9, "gcd": False, "neg": True}
    assert classify_atom("prev_gcd.2.x", lambda t: 9) == (None, True)
    assert classify_atom("combo_strike", lambda t: 9)[0]["neg"] is True
    assert bind_own({"t": "any", "g": [{"t": "prev", "own": True, "neg": True}]}, 7)["g"][0]["id"] == 7
    # a member needing no gate of its own is still an alternative: do not silently drop it
    assert classify_if("talent.foo|buff.x.up", r) == ([], True)
    # unknown token anywhere in the group -> the whole line delegates, as before
    assert classify_if("buff.x.up|buff.nope.up", r) == ([], True)
    # a bracket around a single atom is not a group
    assert classify_if("(buff.x.up)", r) == ([{"t": "buff", "id": 101, "neg": False}], False)

    # count_fails: bare top-level count atom drops the entry off the wrong tier;
    # an OR-embedded count is not a hard gate and must be kept.
    assert count_fails("active_enemies>=3", 1) and not count_fails("active_enemies>=3", 3)
    assert count_fails("spell_targets<=2", 3) and not count_fails("spell_targets<=2", 1)
    assert not count_fails("active_enemies>=3|buff.x.up", 1)     # OR -> not a hard gate, keep
    assert count_fails("buff.x.up&active_enemies>=3", 1)         # AND count fails at k=1 -> drop
    assert not count_fails("", 1) and not count_fails("buff.x.up", 1)
    assert count_fails("active_enemies>=3|active_enemies>=4", 1)  # every branch ruled out
    assert not count_fails("(active_enemies>=2|buff.x.up)&!buff.y.up", 1)  # rescued by the buff
    assert not count_fails("!spell_targets.swipe_cat>4", 5)      # negated count: no opinion
    # the count read through a variable, both shapes
    VARMAP.update(targets="spell_targets.shuriken_storm", aoe="spell_targets.x>=3")
    assert count_fails("variable.targets>1", 1) and not count_fails("variable.targets>1", 2)
    assert count_fails("variable.aoe", 1) and not count_fails("variable.aoe", 3)
    assert not count_fails("variable.aoe|buff.x.up", 1)
    # a talent-scaled threshold rules the tier out only when every version of it fails
    assert count_fails("variable.targets>=(3-talent.potent_powder)", 1)
    assert not count_fails("variable.targets>=(3-talent.potent_powder)", 2)
    assert not count_fails("spell_targets.x>=trinket.1.cooldown.duration", 1)   # unreadable
    assert not count_fails("spell_targets.chain_lightning>?4", 1)               # max, not a test
    VARMAP.clear()
    assert not count_fails("variable.targets>1", 1)              # unknown variable: no opinion
    # phase_gate: opener/ender-only lines defer; anything with combat state does not.
    assert phase_gate("fight_remains<2") and phase_gate("time<4")
    assert phase_gate("fight_remains<8|gcd.max") and not phase_gate("buff.x.up&fight_remains<2")
    assert not phase_gate("") and not phase_gate("cooldown.x.ready")
    # branch_defer: a set-bonus gate (direct or via a variable) defers the branch.
    assert branch_defer("set_bonus.tww3_4pc&spell_targets=1", {})
    assert branch_defer("variable.t&spell_targets=1", {"t": "hero_tree.x&set_bonus.tww3_4pc"})
    assert not branch_defer("variable.t", {"t": "buff.x.up"}) and not branch_defer("buff.x.up", {})
    # Discrete resources become countable gates; negations still delegate.
    g, d = classify_atom("combo_points>=5", lambda t: None)
    assert g == {"t": "resource", "res": "combo_points", "op": ">=", "n": 5, "deficit": False} and not d
    g, d = classify_atom("soul_shards<3", lambda t: None)
    assert g == {"t": "resource", "res": "soul_shard", "op": "<", "n": 3, "deficit": False} and not d
    # .deficit - pooling conditions. Countable: plain arithmetic at runtime.
    g, d = classify_atom("combo_points.deficit>=2", lambda t: None)
    assert g == {"t": "resource", "res": "combo_points", "op": ">=", "n": 2, "deficit": True} and not d
    # Continuous: the runtime restates it as max-N and flips the comparison.
    g, d = classify_atom("runic_power.deficit<20", lambda t: None)
    assert g == {"t": "power", "res": "runic_power", "op": "<", "n": 20,
                 "ispct": False, "deficit": True} and not d
    assert gate_lua({"t": "resource", "res": "chi", "op": ">=", "n": 2, "deficit": True}) \
        == '{t="resource",res="chi",op=">=",n=2,deficit=true}'
    # Aura stacks. `=` is kept (unlike the power gates) because the runtime can ask
    # ">=n and not >=n+1"; an unresolved aura token still delegates, as does a
    # negation, and `remains` stays delegated because a duration really is secret.
    g, d = classify_atom("buff.maelstrom_weapon.stack>=5", lambda t: 344179)
    assert g == {"t": "stack", "id": 344179, "op": ">=", "n": 5, "tgt": False} and not d
    g, d = classify_atom("debuff.x.stack<2", lambda t: 7)
    assert g == {"t": "stack", "id": 7, "op": "<", "n": 2, "tgt": True} and not d
    assert classify_atom("buff.x.stack=3", lambda t: 7)[0]["op"] == "="
    assert classify_atom("buff.x.stack>=5", lambda t: None) == (None, True)   # unresolved
    assert classify_atom("!buff.x.stack>=5", lambda t: 7) == (None, True)     # negated
    assert classify_atom("buff.x.remains>5", lambda t: 7) == (None, True)     # duration is secret
    assert gate_lua({"t": "stack", "id": 7, "op": "<", "n": 2, "tgt": True}) \
        == '{t="stack",id=7,op="<",n=2,tgt=true}'
    # entry_sig must separate entries that differ ONLY in a key the old hand-listed
    # tuple ignored - the dropped-rotation-line bug that motivated the rewrite.
    mk = lambda gs: {"id": 1, "gates": gs, "delegated": False, "token": "x"}
    assert entry_sig(mk([{"t": "stack", "id": 7, "op": ">=", "n": 2}])) \
        != entry_sig(mk([{"t": "stack", "id": 7, "op": ">=", "n": 2, "tgt": True}]))
    # SCHEMA GUARD. Every key classify_atom can put on a gate must survive
    # gate_lua - a key the classifier emits and the serializer ignores is
    # invisible until it silently changes runtime behaviour, which is exactly how
    # `pct` once shipped inert (every execute gate evaluated as if it had no
    # threshold). The runtime reads these by name, so this is the seam where
    # Python and Lua agree; nothing else checks it.
    SAMPLES = ("cooldown.x.ready", "dot.y.ticking", "buff.z.up", "refreshable",
               "target.health.pct<20", "target.time_to_die<10", "health.pct<35",
               "combo_points>=5", "combo_points.deficit>=2",
               "energy>=50", "mana.pct<30", "runic_power.deficit<20",
               "buff.maelstrom_weapon.stack>=5", "debuff.x.stack<2")
    keys = set()
    for atom in SAMPLES:
        gate, _ = classify_atom(atom, lambda t: 123)
        if gate:
            keys.update(gate.keys())
    for k in sorted(keys - {"t"}):
        probe = {"t": "probe", k: 1 if k in ("id", "n", "pct") else
                 ("x" if k in ("res", "op") else True)}
        assert k + "=" in gate_lua(probe), "gate_lua drops gate key %r" % k
    assert classify_atom("!combo_points>=5", lambda t: None) == (None, True)    # negated -> delegate
    # Stealth: direct atoms, and a variable only when it is PURELY stealth states.
    assert stealth_vars({"stealth": "buff.shadow_dance.up|buff.stealth.up|buff.vanish.up",
                         "mixed": "buff.stealth.up|energy>60", "neg": "!buff.stealth.up"}) == {"stealth"}
    assert classify_atom("stealthed.rogue", lambda t: None) == ({"t": "stealth", "neg": False}, False)
    assert classify_atom("!stealthed.all", lambda t: None) == ({"t": "stealth", "neg": True}, False)
    assert classify_atom("variable.unknown_thing", lambda t: None) == (None, True)
    # scripted encounter events: nothing schedules them in a real fight
    assert fold_raid_events("raid_event.adds.in>=60") is True
    assert fold_raid_events("raid_event.adds.exists") is False
    assert fold_raid_events("!raid_event.adds.exists") is True
    assert fold_raid_events("raid_event.adds.remains>5") is False
    assert fold_raid_events("talent.x&(raid_event.adds.in>=30|fight_remains<=12)") == "talent.x"
    assert fold_raid_events("active_enemies>=2&raid_event.adds.remains>5") is False
    assert fold_raid_events("buff.x.up|raid_event.adds.up") == "buff.x.up"
    assert fold_raid_events("(a|b)&raid_event.adds.in>1") == "(a|b)"   # keeps its grouping
    assert fold_raid_events("raid_event.adds.count>2") is False
    assert fold_raid_events("raid_event.adds.count>variable.x") == "raid_event.adds.count>variable.x"
    STEALTH_VARS.add("stealth")
    assert classify_atom("!variable.stealth", lambda t: None) == ({"t": "stealth", "neg": True}, False)
    STEALTH_VARS.clear()
    assert gate_lua({"t": "stealth", "neg": True}) == '{t="stealth",neg=true}'
    # Continuous resources become THRESHOLD gates (were delegated before threshold
    # gates existed). Absolute values stay absolute here - the runtime converts to a
    # percentage with UnitPowerMax, which only it can read.
    g, d = classify_atom("energy>=50", lambda t: None)
    assert g == {"t": "power", "res": "energy", "op": ">=", "n": 50,
                 "ispct": False, "deficit": False} and not d
    g, d = classify_atom("astral_power>=90", lambda t: None)
    assert g == {"t": "power", "res": "astral_power", "op": ">=", "n": 90,
                 "ispct": False, "deficit": False} and not d
    g, d = classify_atom("mana.pct<30", lambda t: None)
    assert g == {"t": "power", "res": "mana", "op": "<", "n": 30,
                 "ispct": True, "deficit": False} and not d
    # Serialization must carry the threshold through - a dropped pct silently
    # disabled every execute gate the first time this shipped.
    assert gate_lua({"t": "execute", "op": "<", "pct": 20}) == '{t="execute",op="<",pct=20}'
    assert gate_lua({"t": "power", "res": "mana", "op": "<", "n": 30, "ispct": True}) \
        == '{t="power",res="mana",op="<",n=30,ispct=true}'
    assert classify_atom("energy=50", lambda t: None) == (None, True)     # = not expressible
    assert classify_atom("!energy>=50", lambda t: None) == (None, True)   # negated -> delegate
    # Execute keeps its per-spell percentage; time_to_die stays the generic flag.
    g, d = classify_atom("target.health.pct<20", lambda t: None)
    assert g == {"t": "execute", "op": "<", "pct": 20} and not d
    g, d = classify_atom("target.health.pct<35", lambda t: None)
    assert g == {"t": "execute", "op": "<", "pct": 35} and not d
    g, d = classify_atom("target.time_to_die<10", lambda t: None)
    assert g == {"t": "execute", "neg": False} and not d
    g, d = classify_atom("health.pct<35", lambda t: None)
    assert g == {"t": "health", "op": "<", "pct": 35} and not d

    # ANCHORING GUARD. A prefix match swallows an atom's comparison tail and emits a gate
    # that states the opposite of the line: `cooldown.x.remains>10` means 10s still to go,
    # not ready, and `buff.x.react<2` ("not capped") became a plain is-up gate - which the
    # runtime treats as a live window and promotes the ability like a proc. Anchored, an
    # atom with a tail delegates instead.
    assert classify_atom("cooldown.x.remains>10", lambda t: 1) == (None, True)
    assert classify_atom("buff.x.react<2", lambda t: 1) == (None, True)
    assert classify_atom("dot.x.remains<5", lambda t: 1) == (None, True)
    # ...while the bare boolean forms still gate.
    assert classify_atom("cooldown.x.ready", lambda t: 1)[0] == {"t": "cd", "id": 1, "neg": False}
    assert classify_atom("buff.x.up", lambda t: 7)[0] == {"t": "buff", "id": 7, "neg": False}
    assert classify_atom("dot.x.ticking", lambda t: 7)[0] == {"t": "dot", "id": 7}
    # An unresolved dot delegates rather than emitting an id-less gate the runtime can't use.
    assert classify_atom("dot.x.ticking", lambda t: None) == (None, True)
    # PRECEDENCE GUARD. `&` binds tighter than `|`, so a depth-0 `|` makes the whole line a
    # disjunction: split_and hands back atoms from BOTH branches, and emitting them together
    # would invent a requirement the source never states. The disjunction is kept as a group
    # with that structure intact - never flattened into the gate list beside it.
    ids = {"a": 1, "b": 2, "c": 3}.get
    assert classify_if("buff.a.up&buff.b.up|buff.c.up", ids) == ([{"t": "any", "g": [
        {"t": "all", "g": [{"t": "buff", "id": 1, "neg": False},
                           {"t": "buff", "id": 2, "neg": False}]},
        {"t": "buff", "id": 3, "neg": False}]}], False)
    # A parenthesized OR is not top level - `c` really is required alongside it, and the
    # bracket is now kept as a group instead of costing the line its gates.
    g, d = classify_if("(buff.a.up|buff.b.up)&buff.c.up", ids)
    assert not d and g == [
        {"t": "any", "g": [{"t": "buff", "id": 1, "neg": False},
                           {"t": "buff", "id": 2, "neg": False}]},
        {"t": "buff", "id": 3, "neg": False}], g

    # Empower tier: parsed off the mod, serialized, and part of the dedup signature. The
    # last two are what a dropped key looks like - the data still generates, just without
    # the tier, exactly like the gate keys that went missing before the schema guard.
    e = make_entry("consumption", {"empower_to": "1"}, lambda t: 42, set(), 1)
    assert e.get("empower") == 1
    assert "empower=1" in entry_lua(e)
    assert entry_sig(e) != entry_sig(make_entry("consumption", {}, lambda t: 42, set(), 1))
    assert make_entry("x", {"empower_to": "0"}, lambda t: 42, set(), 1).get("empower") is None


def main():
    _selftest()
    only = None
    if "--spec" in sys.argv:
        only = sys.argv[sys.argv.index("--spec") + 1]

    bridge = SimcBridge(CSV_DIR)
    load_aura_secs(bridge)
    assert AURA_SECS.get(5217) == 10, "Tiger's Fury base duration missing: SpellMisc/SpellDuration columns moved"
    # Base cooldowns (ms) for the burst-anchor floor: procs/pseudo buffs have no
    # cooldown row and mini-CDs fall under MIN_ANCHOR_CD_MS. Charge-based majors
    # (Zenith: 2 charges @ 90s) carry their real weight in ChargeRecoveryTime,
    # not RecoveryTime - fold that in via the charge-category join.
    cds = {}
    for r in bridge._rows("SpellCooldowns"):
        sid = int(r["SpellID"] or 0)
        eff = max(int(r["RecoveryTime"] or 0), int(r["CategoryRecoveryTime"] or 0))
        if sid and eff > cds.get(sid, 0):
            cds[sid] = eff
    charge_cat = {int(r["ID"]): int(r["ChargeRecoveryTime"] or 0)
                  for r in bridge._rows("SpellCategory")}
    for r in bridge._rows("SpellCategories"):
        if int(r.get("DifficultyID") or 0) != 0:
            continue
        sid = int(r["SpellID"] or 0)
        recharge = charge_cat.get(int(r["ChargeCategory"] or 0), 0)
        if sid and recharge > cds.get(sid, 0):
            cds[sid] = recharge
    files = sorted(glob.glob(os.path.join(APL_DIR, "*.simc")))
    all_specs = {}          # speckey -> {ctx: list}
    report = []             # (name, speckey, counts, residue)
    for f in files:
        name = os.path.basename(f)[:-5]
        if only and name != only:
            continue
        info = spec_from_filename(name, bridge)
        if not info:
            report.append((name, "?", {}, ["<spec name unmatched>"]))
            continue
        cls, specname, speckey = info
        resolve = bridge.resolver(cls, specname, CURATED.get(speckey, {}))
        unresolved = set()
        text = open(f, encoding="utf-8").read()
        lists = drop_raid_events(parse_apl(text))
        varmap = build_varmap(lists)
        VARMAP.clear()
        VARMAP.update(varmap)
        STEALTH_VARS.clear()
        STEALTH_VARS.update(stealth_vars(varmap))

        BUILD["talent"], BUILD["hero"] = bridge.build_resolver(cls, specname)
        tier_lists = {ctx: flatten(lists, k, resolve, unresolved, varmap) for ctx, k in TIERS}
        # dedup: keep st; keep aoe if != st; keep cleave only if its fallback would differ
        contexts = {}
        st = tier_lists["st"]
        contexts["st"] = st
        if list_sig(tier_lists["aoe"]) != list_sig(st):
            contexts["aoe"] = tier_lists["aoe"]
        cl = tier_lists["cleave"]
        # Compare against what the runtime fallback (cleave -> aoe -> st) would resolve to:
        # a cleave list equal to st must still ship when aoe differs, or two targets rank
        # by the AoE priority.
        if list_sig(cl) != list_sig(contexts.get("aoe", st)):
            contexts["cleave"] = cl

        anchors = burst_anchors(text, resolve, cds, unresolved)
        if anchors:
            contexts["burst"] = anchors

        all_specs[speckey] = contexts
        counts = {c: len(merge(v)) for c, v in contexts.items() if c != "burst"}
        # residue minus anything SKIP would have caught (dot-name refs etc. already excluded)
        report.append((name, speckey, counts, sorted(unresolved)))

    # --- write -----------------------------------------------------------------
    # A single-spec (--spec) run only builds ONE spec; writing that over the shipped
    # file would wipe every other spec. Refuse to overwrite the full data file in that
    # case unless SIMC_OUT is set explicitly (--print still shows the result).
    out_path = os.environ.get("SIMC_OUT")
    if not out_path and only:
        out_path = None
        print("NOTE: --spec is a single-spec preview; not overwriting Data/SimcRotations.lua.")
        print("      Set SIMC_OUT=<path> to write, or run without --spec to regenerate all.")
    elif not out_path:
        out_path = os.path.join(ROOT, "Data", "SimcRotations.lua")
    if out_path:
        body = HEADER[:]
        for speckey in sorted(all_specs):
            body.append(emit_spec(speckey, all_specs[speckey]))
        body += ["})", ""]
        with open(out_path, "w", encoding="utf-8", newline="\n") as fh:
            fh.write("\n".join(body))

    # --- report ----------------------------------------------------------------
    print("%-26s %-12s %-22s residue (unresolved castable tokens)" % ("apl", "speckey", "entries st/cl/aoe"))
    print("-" * 100)
    tot_res = 0
    for name, speckey, counts, residue in report:
        cnt = "%s/%s/%s" % (counts.get("st", 0), counts.get("cleave", "-"), counts.get("aoe", "-"))
        tot_res += len(residue)
        print("%-26s %-12s %-22s %s" % (name, speckey, cnt, " ".join(residue) if residue else "-- clean --"))
    print("-" * 100)
    print("%s  (%d specs, %d total unresolved tokens across all specs)"
          % ("wrote " + out_path if out_path else "(no file written)", len(all_specs), tot_res))

    if only or "--print" in sys.argv:
        for speckey, contexts in all_specs.items():
            for ctx, lst in contexts.items():
                if ctx == "burst":
                    continue
                print("\n=== %s / %s ===" % (speckey, ctx.upper()))
                for e in merge(lst):
                    gs = " ".join(g["t"] + (":%d" % g["id"] if g.get("id") else "")
                                  + ("!" if g.get("neg") else "") for g in e["gates"]) or "-"
                    print("  %-22s [%s]%s" % (e["token"], gs, "  DELEG" if e["delegated"] else ""))


if __name__ == "__main__":
    main()
