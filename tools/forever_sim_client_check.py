# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026 wealdly
"""Does the WoW Forever simulator deal what the client data says?

    python tools/forever_sim_client_check.py --sim <patched simulator checkout> [--class rogue,hunter]
                                             [--levels 10,20,30] [--jobs 2] [--out report.md]

For every class, spec and level this asks the simulator's own "wowsimcli spells --probe"
(sim/core/spell_probe_local.go, in tools/forever-sim-patches) to cast each spell a bare character has
and compares what came out with Documentation/wow_spell_csv_forever: hit range with per-level
growth, spell power coefficient, weapon percent, step per combo point, tick count and length,
cast time, global cooldown, cooldown (own and shared), cost, target cap, whether it can crit and
whether it can miss. The client spell is followed through its triggers and through the
"$<id>s1" references of its description to the spell that carries the damage.

The simulator is measured, not read: a rank table can be right while the code that uses it
multiplies the number again. The report lists every mismatch, the accepted differences (ACCEPTED,
each with its reason) and every spell that could not be compared, with why. Exit status 1 when a
mismatch is not explained.

What the client does not hold cannot be checked: attack power coefficients live on the server
except where a tooltip states one. Those the simulator uses are listed, not judged.
"""
import argparse
import csv
import glob
import json
import os
import re
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import check_forever_apl as cfa  # noqa: E402
import forever_sim_bench as bench  # noqa: E402

LEVELS = (10, 20, 30, 40, 50, 60)
PROBE_TARGETS = 10          # more than any capped spell hits, no more than an area takes at full damage
PROBE_INPUT = 1000.0        # sim/core/spell_probe_local.go: spell power, attack power, weapon damage
PROBE_MANA = 10000.0        # and the maximum mana it gives everybody
PROBE_HORIZON_MS = 35000    # the probe stops watching after this long

# --- the client side -----------------------------------------------------------------------
CANNOT_CRIT = 0x20000000        # Attributes_2
ALWAYS_HIT = 0x40000            # Attributes_3
PERIODIC_CAN_CRIT = 0x200       # Attributes_8
OFF_HAND = 0x1000000            # Attributes_3: strikes with the off-hand weapon, at half damage
CHANNELED = 0x4 | 0x40          # Attributes_1
DAMAGE_SHIELD = 43              # EffectAura: damages an attacker (Holy Shield's blocks)
ENEMY_AREAS = {7, 8, 15, 16, 22, 24, 28, 53, 54, 104}   # ImplicitTarget kinds that take every enemy in an area
POWER = {0: "mana", 1: "rage", 2: "focus", 3: "energy"}
SPELL_REFERENCE = re.compile(r"\$(?:\{[^}]*?)?(\d{3,})[smoSMO]\d")
QUOTED_TICKS = re.compile(r"additional \$\{\$(\d+)m1\*\d+\}[^.]*over \$d")
WEAPON_SPEED_PROC = re.compile(r"\$\{\$(\d+)m1/25\+\(\$(\d+)m1\)\}")
FIRST_ENEMIES = re.compile(r"first \$s(\d) enemies")
AP_IN_TEXT = re.compile(r"\$r?ap\s*\*\s*\(?\s*\$(\d*)[sm](\d)\s*/\s*100", re.I)
AP_LITERAL = re.compile(r"(\d*\.\d+)\s*\*\s*\$r?ap\b|\$r?ap\s*\*\s*(\d*\.\d+)", re.I)


def num(value):
    try:
        return float(value or 0)
    except ValueError:
        return 0.0


class Client:
    """The spell tables this check needs, by spell id. Built from the CSV folder, or from plain
    dicts of rows in the tests."""

    TABLES = ("SpellName", "Spell", "SpellEffect", "SpellLevels", "SpellMisc", "SpellCooldowns", "SpellCategories",
              "SpellPower", "SpellTargetRestrictions", "SpellDuration", "SpellCastTimes")

    def __init__(self, tables):
        self.names = {int(r["ID"]): r["Name_lang"] for r in tables.get("SpellName", ())}
        self.text = {int(r["ID"]): r for r in tables.get("Spell", ())}
        self.effects, self.power = {}, {}
        for r in tables.get("SpellEffect", ()):
            if r.get("DifficultyID", "0") == "0":
                self.effects.setdefault(int(r["SpellID"]), []).append(r)
        for rows in self.effects.values():
            rows.sort(key=lambda r: num(r.get("EffectIndex")))
        for r in tables.get("SpellPower", ()):
            self.power.setdefault(int(r["SpellID"]), []).append(r)
        self.one = {}
        for table in ("SpellLevels", "SpellMisc", "SpellCooldowns", "SpellCategories", "SpellTargetRestrictions"):
            self.one[table] = {int(r["SpellID"]): r for r in tables.get(table, ()) if r.get("DifficultyID", "0") == "0"}
        self.durations = {r["ID"]: r for r in tables.get("SpellDuration", ())}
        self.chains = {}
        self.casts = {r["ID"]: num(r["Base"]) for r in tables.get("SpellCastTimes", ())}

    @classmethod
    def load(cls, folder):
        tables = {}
        for table in cls.TABLES:
            files = sorted(glob.glob(os.path.join(folder, table + ".*.csv")))
            if not files:
                sys.exit("missing %s in %s" % (table, folder))
            with open(files[-1], encoding="utf-8-sig", newline="") as handle:
                tables[table] = list(csv.DictReader(handle))
        client = cls(tables)
        client.build = re.search(r"SpellEffect\.(.+)\.csv", os.path.basename(
            sorted(glob.glob(os.path.join(folder, "SpellEffect.*.csv")))[-1])).group(1)
        return client

    def field(self, table, spell, column):
        return num(self.one[table].get(spell, {}).get(column))

    def flag(self, spell, column, bit):
        return bool(int(self.field("SpellMisc", spell, column)) & bit)

    def rank(self, spell):
        return self.text.get(spell, {}).get("NameSubtext_lang") or ""

    def learn_chains(self, cls):
        """spell id -> the ids of its ranks the class can learn, in learn order."""
        if cls not in self.chains:
            _, by_id = cfa.class_chains(cfa.CLASS_MASK[cls])
            self.chains[cls] = {spell: [int(i) for i, _ in chain] for spell, chain in by_id.items()}
        return self.chains[cls]

    def learned_at(self, spell):
        return int(self.field("SpellLevels", spell, "SpellLevel") or self.field("SpellLevels", spell, "BaseLevel"))

    def growth_levels(self, spell, level):
        """Levels of per-level growth: from the spell's level to the caster's, stopping at MaxLevel."""
        cap = self.field("SpellLevels", spell, "MaxLevel")
        base = max(self.field("SpellLevels", spell, "BaseLevel"), self.field("SpellLevels", spell, "SpellLevel"))
        return max((min(level, cap) if cap else level) - base, 0)

    def points(self, spell, effect, level):
        return num(effect.get("EffectBasePointsF")) + (
            num(effect.get("EffectRealPointsPerLevel")) * self.growth_levels(spell, level))

    def duration_ms(self, spell, combo):
        row = self.durations.get(self.one["SpellMisc"].get(spell, {}).get("DurationIndex"), {})
        length = num(row.get("Duration")) + num(row.get("DurationPerResource")) * combo
        longest = num(row.get("MaxDuration"))
        return min(length, longest) if longest > 0 else length

    def referenced(self, spell):
        """Spells whose numbers the description or the buff text of this one quotes."""
        row = self.text.get(spell, {})
        found = []
        for column in ("Description_lang", "AuraDescription_lang"):
            for match in SPELL_REFERENCE.finditer(row.get(column) or ""):
                child = int(match.group(1))
                if child != spell and child in self.effects and child not in found:
                    found.append(child)
        return found

    def stated_ap(self, spell):
        """The attack power coefficient the tooltip states, or None."""
        row = self.text.get(spell, {})
        text = row.get("Description_lang") or ""
        match = AP_IN_TEXT.search(text)
        if match:
            source, index = int(match.group(1) or spell), int(match.group(2)) - 1
            for effect in self.effects.get(source, ()):
                if num(effect.get("EffectIndex")) == index:
                    return num(effect.get("EffectBasePointsF")) / 100.0
        match = AP_LITERAL.search(text)
        return float(match.group(1) or match.group(2)) if match else None

    # Effect kinds that carry a number of their own.
    HIT = {2: "damage", 9: "damage", 10: "heal"}
    WEAPON_FLAT = {17, 58, 121}
    WEAPON_PERCENT = 31
    MANA_SHARE = re.compile(r"Spell Damage equal to \$s(\d)% of your maximum Mana")
    TICK = {3: "damage", 53: "damage", 8: "heal"}
    AURAS = {6, 27, 35, 65, 119, 128, 129, 143, 202}
    TRIGGERED = {32, 64, 142, 148, 151}

    def components(self, spell, level, seen=()):
        """What one cast deals: a list of parts, each the id it comes from, its kind (damage or
        heal), whether it ticks, and its numbers at five combo points and at one."""
        if spell in seen or len(seen) > 4:
            return []
        seen = tuple(seen) + (spell,)
        out, low, high, share, percent, weapon, dummies = [], 0.0, 0.0, 0.0, 1.0, False, []
        for effect in self.effects.get(spell, ()):
            kind, aura = int(num(effect.get("Effect"))), int(num(effect.get("EffectAura")))
            child = int(num(effect.get("EffectTriggerSpell")))
            if kind in self.HIT:
                out.append(self.part(spell, effect, level, self.HIT[kind]))
            elif kind in self.WEAPON_FLAT:
                one, weapon = self.part(spell, effect, level, "damage"), effect
                low, high, share = low + one["low"], high + one["high"], share + one["sp"]
            elif kind == self.WEAPON_PERCENT:
                percent, weapon = percent * self.points(spell, effect, level) / 100.0, effect
                share += self.part(spell, effect, level, "damage")["sp"]
            elif kind in self.AURAS and aura == DAMAGE_SHIELD:
                out.append(self.part(spell, effect, level, "damage"))
            elif kind in self.TRIGGERED and child:
                out += self.components(child, level, seen)
            elif kind in self.AURAS and aura in self.TICK:
                out.append(self.ticking(self.part(spell, effect, level, self.TICK[aura]), spell, effect))
            elif kind in self.AURAS and aura in (23, 227) and child:
                out += [self.ticking(part, spell, effect) for part in self.components(child, level, seen)
                        if not part.get("ticks")]
            elif kind in self.AURAS and aura == 226:
                dummies.append(effect)
            elif kind == 3 and self.states_own_damage(spell, effect):
                out.append(self.part(spell, effect, level, "damage"))
        if weapon:
            percent *= 0.5 if self.flag(spell, "Attributes_3", OFF_HAND) else 1.0
            part = self.part(spell, weapon, level, "damage")
            # The weapon percentage scales the flat amount and the spell power share with it (measured on the
            # beta for Holy Strike and Seal of Command).
            part.update(low=low * percent, high=high * percent, low_one=low * percent, sp=share * percent, weapon=percent)
            out.append(part)
        out += self.quoted_ticks(spell, level, seen, dummies)
        if not out:
            out += self.weapon_speed_proc(spell, level)
        if not out:
            # Scripted on the server, a summoned totem or trap, or a proc: the numbers sit in the spell the
            # tooltip quotes.
            beat = dummies[0] if dummies else None
            for child in self.referenced(spell):
                if child in {part["id"] for part in out}:
                    continue    # a trap's burn, which its explosion already sets off
                for part in self.components(child, level, seen):
                    out.append(self.ticking(part, spell, beat) if beat is not None and not part.get("ticks") else part)
        share = self.MANA_SHARE.search(self.text.get(spell, {}).get("Description_lang") or "")
        for effect in self.effects.get(spell, ()) if share and out else ():
            if num(effect.get("EffectIndex")) == int(share.group(1)) - 1:
                extra = num(effect.get("EffectBasePointsF")) / 100.0 * PROBE_MANA * out[0]["sp"]
                out[0].update({key: out[0][key] + extra for key in ("low", "high", "low_one")})
        return self.first_enemies(spell, level, out)

    def quoted_ticks(self, spell, level, seen, dummies):
        """An area that burns on after its own hit (Flamestrike): the tooltip quotes the tick as
        "additional ${$<id>m1*4}", the spell itself holds only the empty beat."""
        match = QUOTED_TICKS.search(self.text.get(spell, {}).get("Description_lang") or "")
        if not match or not dummies or int(match.group(1)) in seen:
            return []
        return [self.ticking(part, spell, dummies[0]) for part in self.components(int(match.group(1)), level, seen)[:1]]

    def weapon_speed_proc(self, spell, level):
        """An imbue whose tooltip divides a number by 25 for the slowest weapon (Flametongue): a hundredth of
        that number per second of weapon speed."""
        match = WEAPON_SPEED_PROC.search(self.text.get(spell, {}).get("Description_lang") or "")
        if not match:
            return []
        child = int(match.group(1))
        part = self.part(child, self.effects[child][0], level, "damage")
        for key in ("low", "high", "low_one"):
            part[key] *= TWO_HAND_SPEED / 100.0
        part["sp"] = self.part(int(match.group(2)), self.effects[int(match.group(2))][0], level, "damage")["sp"]
        return [part]

    def first_enemies(self, spell, level, parts):
        """Two amounts of which the tooltip gives the second to the first $sN enemies only (Consecration): one
        part for them with both amounts, one for everybody else with the first."""
        match = FIRST_ENEMIES.search(self.text.get(spell, {}).get("Description_lang") or "")
        if not match or len(parts) != 2:
            return parts
        cap = next((int(num(e.get("EffectBasePointsF"))) for e in self.effects[spell]
                    if num(e.get("EffectIndex")) == int(match.group(1)) - 1), 0)
        everyone, extra = parts
        both = dict(everyone, targets=cap)
        for key in ("low", "high", "low_one", "step", "sp"):
            both[key] += extra[key]
        return [both, dict(everyone, targets=PROBE_TARGETS - cap)]

    def states_own_damage(self, spell, effect):
        """A scripted effect whose own points the tooltip calls damage (Execute)."""
        text = self.text.get(spell, {}).get("Description_lang") or ""
        return bool(re.search(r"\$[sm]%d (?:\w+ )?damage" % (int(num(effect.get("EffectIndex"))) + 1), text))

    def part(self, spell, effect, level, kind):
        points, spread = self.points(spell, effect, level), num(effect.get("Variance"))
        step = num(effect.get("EffectPointsPerResource"))
        physical = int(self.field("SpellMisc", spell, "SchoolMask")) == 1
        chain, cap = num(effect.get("EffectChainTargets")), self.field("SpellTargetRestrictions", spell, "MaxTargets")
        area = {int(num(effect.get("ImplicitTarget_0"))), int(num(effect.get("ImplicitTarget_1")))} & ENEMY_AREAS
        return {
            "id": spell, "kind": kind,
            "low": points * (1 - spread / 2) + step * 5, "high": points * (1 + spread / 2) + step * 5,
            "low_one": points * (1 - spread / 2) + step, "step": step,
            # A physical row's coefficient is for bonus physical damage, not spell power.
            "sp": 0.0 if physical else num(effect.get("EffectBonusCoefficient")),
            "ap": num(effect.get("BonusCoefficientFromAP")) or None,
            "targets": int(chain) if chain > 1 else min(int(cap) or PROBE_TARGETS, PROBE_TARGETS) if area else 1,
            "crit": not self.flag(spell, "Attributes_2", CANNOT_CRIT),
            "always_hit": self.flag(spell, "Attributes_3", ALWAYS_HIT),
        }

    def ticking(self, part, holder, effect):
        """The part as the ticks of an aura held by another spell (or its own)."""
        period = num(effect.get("EffectAuraPeriod"))
        part = dict(part, periodMs=period)
        for key, combo in (("ticks", 5), ("ticks_one", 1)):
            part[key] = int(round(self.duration_ms(holder, combo) / period, 3)) if period else 0
        if part["id"] == holder:
            part["crit"] = part["crit"] and self.flag(holder, "Attributes_8", PERIODIC_CAN_CRIT)
        return part

    def cast(self, spell, base_mana):
        """Cast time, cooldowns, global cooldown and cost."""
        misc = self.one["SpellMisc"].get(spell, {})
        out = {"castMs": max(self.casts.get(misc.get("CastingTimeIndex"), 0.0), 0.0),
               "gcdMs": self.field("SpellCooldowns", spell, "StartRecoveryTime"),
               "cooldownMs": max(self.field("SpellCooldowns", spell, "RecoveryTime"),
                                 self.field("SpellCooldowns", spell, "CategoryRecoveryTime")),
               "costType": "", "cost": 0.0}
        for row in sorted(self.power.get(spell, ()), key=lambda r: num(r.get("OrderIndex"))):
            kind = POWER.get(int(num(row.get("PowerType"))))
            flat, percent = num(row.get("ManaCost")), num(row.get("PowerCostPct"))
            if not kind or not (flat or percent):
                continue
            out["costType"] = kind
            out["cost"] = flat / (10.0 if kind == "rage" else 1.0) + percent / 100.0 * (base_mana if kind == "mana" else 100)
            break
        return out


# --- the simulator side --------------------------------------------------------------------
def series_by_key(probe, name):
    return {(s["id"], s["tag"], s.get("unit", ""), bool(s.get("periodic")), bool(s.get("heal"))): s
            for s in (probe.get("inputs") or {}).get(name, ())}


def observed_parts(probe, pet=False):
    """The probe's series as parts shaped like Client.components. A pet goes on casting by itself, so of its
    direct hits only the first is the probe's."""
    runs = {name: series_by_key(probe, name) for name in
            ("low", "high", "spellPower", "attackPower", "weapon", "combo", "resource", "crit", "miss")}
    out = []
    for key, low in runs["low"].items():
        def first(name):
            # The mean over the ticks: some climb or fall over the duration while the client holds one number.
            values = runs[name].get(key, {}).get("values")
            if values and pet and not key[3]:
                return values[0]
            return sum(values) / len(values) if values else None
        if key not in runs["high"]:
            continue    # only with the dice at their lowest: another effect's chance proc, not this spell
        base = first("low")
        times, one = low["timesMs"], runs["combo"].get(key, {})
        ticking = bool(low.get("periodic")) or (len(times) > 1 and not pet)
        part = {"id": low["id"], "tag": low["tag"], "unit": low.get("unit", ""), "kind": "heal" if low.get("heal") else "damage",
                "low": base, "high": first("high") if first("high") is not None else base, "low_one": first("combo"),
                "multiplier": low["multiplier"], "targets": low["targets"]}
        for field, name in (("sp", "spellPower"), ("ap", "attackPower"), ("weapon", "weapon")):
            part[field] = None if first(name) is None else (first(name) - base) / PROBE_INPUT
        part["resource"] = None if first("resource") is None else first("resource") - base
        if ticking:
            part["ticks"], part["ticks_one"] = len(times), len(one.get("timesMs") or ())
            part["periodMs"] = (times[-1] - times[0]) / float(len(times) - 1) if len(times) > 1 else times[0]
            part["cut"] = times[-1] + part["periodMs"] > PROBE_HORIZON_MS
        part["crit"] = bool(runs["crit"].get(key, {}).get("crits"))
        missed = runs["miss"].get(key)
        part["always_hit"] = bool(missed) and missed["landed"] >= len(missed["values"])
        if part["low"] or part["high"] or part["weapon"] or part["sp"] or part["kind"] == "damage":
            out.append(part)
    return out


# --- comparing -----------------------------------------------------------------------------
def close(sim, client, absolute, relative=0.005):
    return abs(sim - client) <= max(absolute, abs(client) * relative)


def same_amount(got, want):
    """The mean within half a percent, and ends no further off than rounding them to whole points."""
    if all(got[end] == int(got[end]) and abs(got[end] - want[end]) < 0.5 for end in ("low", "high")):
        return True
    middle = (want["low"] + want["high"]) / 2
    return close((got["low"] + got["high"]) / 2, middle, 0.05 if middle < 20 else 0.3) and all(
        close(got[end], want[end], 1.0, 0.02) for end in ("low", "high"))


def pair_parts(client_parts, sim_parts):
    """Match the simulator's parts to the client's: the same spell and kind first, then the same
    kind in order. Returns (pairs, client parts left, simulator parts left)."""
    left, rest, pairs = list(client_parts), list(sim_parts), []
    # The client's rows need not say that a scripted spell ticks, so that is the last thing to give way.
    for fields in (("id", "ticks", "targets"), ("id", "ticks"), ("ticks", "targets"), ("ticks",), ()):
        for part in list(rest):
            match = next((c for c in left if c["kind"] == part["kind"] and all(
                bool(c.get("ticks")) == bool(part.get("ticks")) if field == "ticks" else c[field] == part[field]
                for field in fields)), None)
            if match is not None:
                rest.remove(part)
                left.remove(match)
                pairs.append((match, part))
    return pairs, left, rest


def compare_parts(client_parts, sim_parts, stated_ap=None, spell=None):
    """Yields (field, simulator value, client value) for everything that differs."""
    pairs, missing, extra = pair_parts(client_parts, sim_parts)
    several = len(client_parts) > 1 or len(sim_parts) > 1
    for want, got in pairs:
        ticking = bool(want.get("ticks")) and bool(got.get("ticks"))
        label = ("tick " if got.get("ticks") else "hit ") if several or got.get("ticks") else ""
        if not same_amount(got, want):
            yield label + "amount", (got["low"], got["high"]), (want["low"], want["high"])
        elif want["step"] and got["low_one"] is not None and not close((got["low"] - got["low_one"]) / 4, want["step"], 0.02):
            yield label + "step per combo point", (got["low"] - got["low_one"]) / 4, want["step"]
        if got["sp"] is not None and not close(got["sp"], want["sp"], 0.0011):
            yield label + "spell power coefficient", got["sp"], want["sp"]
        ap = want["ap"] or stated_ap
        if ap and got["ap"] is not None and not close(got["ap"], ap, 0.0011):
            yield label + "attack power coefficient", got["ap"], ap
        if got["weapon"] is not None and not close(got["weapon"], want.get("weapon", 0.0), 0.002):
            yield label + "weapon damage share", got["weapon"], want.get("weapon", 0.0)
        if ticking:
            if got["ticks"] != want["ticks"] and not (got.get("cut") and got["ticks"] < want["ticks"]):
                yield label + "count", got["ticks"], want["ticks"]
            if want["ticks_one"] != want["ticks"] and got["ticks_one"] != want["ticks_one"]:
                yield label + "count at one combo point", got["ticks_one"], want["ticks_one"]
            if not close(got["periodMs"], want["periodMs"], 1):
                yield label + "length (ms)", got["periodMs"], want["periodMs"]
        if got["targets"] != want["targets"]:
            yield label + "targets", got["targets"], want["targets"]
        if want["kind"] == "heal":
            continue    # a heal cannot miss, and its crits are not the simulator's business
        if got["crit"] != want["crit"]:
            yield label + "can crit", got["crit"], want["crit"]
        if got["always_hit"] != want["always_hit"]:
            yield label + "always hits", got["always_hit"], want["always_hit"]
    for want in missing:
        if want["kind"] == "heal":
            continue    # the simulator models damage: the healing half of a spell is not its business
        yield ("tick " if want.get("ticks") else "hit ") + want["kind"], "none", "%s (spell %d)" % (shown(want["low"]), want["id"])
    for got in extra:
        if got["kind"] == "heal" or not (got["low"] or got["weapon"] or got["sp"]):
            continue
        if got["id"] != spell and spell is not None:
            continue    # reported by check_result as another spell this one sets off
        yield ("tick " if got.get("ticks") else "hit ") + got["kind"], "%s (spell %d)" % (shown(got["low"]), got["id"]), "none"


def compare_cast(want, got):
    """Yields (field, simulator value, client value) for a dumped spell against Client.cast."""
    for field, slack in (("castMs", 1), ("gcdMs", 1)):
        if not close(got[field], want[field], slack, 0):
            yield {"castMs": "cast time (ms)", "gcdMs": "global cooldown (ms)"}[field], got[field], want[field]
    cooldown = max(got["cooldownMs"], got["sharedMs"])
    if not close(cooldown, want["cooldownMs"], 1, 0):
        yield "cooldown (ms)", cooldown, want["cooldownMs"]
    if (got.get("costType") or "") != want["costType"]:
        yield "cost type", got.get("costType") or "none", want["costType"] or "none"
    elif not close(got["cost"], want["cost"], 1.0, 0):
        yield "cost", got["cost"], want["cost"]


def shown(value):
    if isinstance(value, tuple):
        ends = [shown(float(v)) for v in value]
        return ends[0] if ends[0] == ends[1] else "-".join(ends)
    if isinstance(value, bool):
        return "yes" if value else "no"
    if isinstance(value, float):
        return ("%.4f" % value if abs(value) < 2 else "%.2f" % value).rstrip("0").rstrip(".")
    return str(value)


def ratio(sim, client):
    """The simulator's value over the client's (a range by its middle), or None."""
    if isinstance(sim, tuple) and isinstance(client, tuple):
        sim, client = sum(sim), sum(client)
    if isinstance(sim, (bool, str, tuple)) or isinstance(client, (bool, str, tuple)) or not client:
        return None
    return sim / float(client)


def difference(sim, client):
    share = ratio(sim, client)
    if share is not None:
        return "x%.3f" % share
    if isinstance(sim, tuple) and isinstance(client, tuple):
        sim, client = sum(sim) / 2, sum(client) / 2
    return "" if isinstance(sim, (bool, str, tuple)) or isinstance(client, (bool, str, tuple)) else "%+g" % round(sim - client, 4)


# --- the characters ------------------------------------------------------------------------
def _weapon(iid, weapon_type, hand, speed):
    return {"id": iid, "name": "check %d" % iid, "type": 13, "weaponType": weapon_type, "handType": hand,
            "stats": [0.0] * 44, "weaponDamageMin": 10, "weaponDamageMax": 10, "weaponSpeed": speed}


# Statless weapons (the probe sets their damage itself), by equipment slot. Numbers are the simulator's
# WeaponType and HandType values, as in forever_sim_bench.WEAPON_TYPE and HAND_TYPE.
TWO_HAND_SPEED = 3.0
TWO_HAND, ONE_HAND, STAFF = _weapon(990001, 9, 4, TWO_HAND_SPEED), _weapon(990002, 9, 3, 2.0), _weapon(990003, 8, 4, 3.0)
DAGGER, OFF_DAGGER = _weapon(990004, 3, 3, 1.8), _weapon(990005, 3, 3, 1.8)
SHIELD = dict(_weapon(990006, 7, 2, 0), weaponDamageMin=0, weaponDamageMax=0)
BOW = {"id": 990007, "name": "check bow", "type": 14, "rangedWeaponType": 1, "stats": [0.0] * 44,
       "weaponDamageMin": 10, "weaponDamageMax": 10, "weaponSpeed": 3.0}
MAIN, OFF, RANGED = 14, 15, 16


def _pets(option, names, **options):
    return [(name, dict(options, **{option: name})) for name in names]


# class -> [(label, spec field, options, gear)]: together they register every spell the simulator has for the class.
SETUPS = {
    "druid": [("balance", "balanceDruid", {}, {MAIN: STAFF}), ("cat", "feralDruid", {}, {MAIN: STAFF}),
              ("bear", "feralTankDruid", {}, {MAIN: STAFF})],
    "hunter": [(name, "hunter", options, {MAIN: TWO_HAND, RANGED: BOW}) for name, options in _pets(
        "petType", ("PetNone", "Cat", "WindSerpent", "Bat", "Boar", "CarrionBird", "Gorilla", "Scorpid", "Spider", "Turtle"),
        petUptime=1, petAttackSpeed="Two")],
    "mage": [("mage", "mage", {}, {MAIN: STAFF})],
    "paladin": [("retribution", "retributionPaladin", {}, {MAIN: TWO_HAND}),
                ("protection", "protectionPaladin", {"righteousFury": True}, {MAIN: ONE_HAND, OFF: SHIELD})],
    "priest": [("smite", "smitePriest", {}, {MAIN: STAFF}), ("shadow", "shadowPriest", {}, {MAIN: STAFF})],
    "rogue": [("daggers", "rogue", {}, {MAIN: DAGGER, OFF: OFF_DAGGER}), ("sword", "rogue", {}, {MAIN: ONE_HAND, OFF: OFF_DAGGER})],
    "shaman": [("elemental", "elementalShaman", {}, {MAIN: STAFF})] + [
        (name, "enhancementShaman", options, {MAIN: TWO_HAND}) for name, options in _pets(
            "mainHandImbue", ("WindfuryImbue", "FlametongueImbue", "FrostbrandImbue", "RockbiterImbue"))],
    "warlock": [(name, "warlock", options, {MAIN: STAFF}) for name, options in _pets(
        "summon", ("NoSummon", "Imp", "Succubus", "Felhunter", "Voidwalker"))],
    "warrior": [("two-hand", "warrior", {"stance": "WarriorStanceBattle"}, {MAIN: TWO_HAND}),
                ("shield", "tankWarrior", {"stance": "WarriorStanceDefensive"}, {MAIN: ONE_HAND, OFF: SHIELD})],
}
# Holy Wrath and Exorcism take nothing else.
MOB_TYPE = {"paladin": "MobTypeUndead"}
# A cast that only works on a target already under another spell of the caster (names, any rank).
PRELUDES = {"Conflagrate": "Immolate", "Lightning Shield": "Lightning Shield"}


def build_request(cls, setup, level, talents):
    """A bare character of this level against twelve unarmoured targets of its own level."""
    _, field, options, gear = setup
    items, extra = [{} for _ in range(17)], []
    for slot, item in gear.items():
        items[slot] = {"id": item["id"]}
        extra.append(item)
    scenario = {"name": "check", "target_level": level, "elite": False, "_armor_idx": 26, "_health_idx": 34}
    request = bench.build_request(cls, level, talents, (items, extra, {}), scenario, {level: (1000.0, 0.0, 0.0)},
                                  {"type": "TypeAPL", "priorityList": []}, 1, 1)
    player = request["raid"]["parties"][0]["players"][0]
    player.pop(bench.CLASSES[cls]["spec"][0], None)
    player[field] = {"options": options}
    target = request["encounter"]["targets"][0]
    request["encounter"] = {"useHealth": False, "duration": 300, "durationVariation": 0,
                            "targets": [dict(target, name="check %d" % i, mobType=MOB_TYPE.get(cls, target["mobType"])) for i in range(PROBE_TARGETS)]}
    return request


def run_spells(cli, requests, probe, preludes=None):
    with tempfile.TemporaryDirectory(prefix="jac_clientcheck_") as folder:
        paths = [os.path.join(folder, name) for name in ("in.json", "out.json", "preludes.json")]
        for path, data in ((paths[0], requests), (paths[2], preludes or {})):
            with open(path, "w", encoding="utf-8") as handle:
                json.dump(data, handle)
        command = [cli, "spells", "--infile", paths[0], "--outfile", paths[1]]
        if probe:
            command += ["--probe", "--preludes", paths[2]]
        done = subprocess.run(command, capture_output=True, text=True, timeout=600,
                              env=dict(os.environ, GOMAXPROCS="1", WOWSIM_PULL_MODEL="0"), **bench.low_priority_args())
        if done.returncode or not os.path.exists(paths[1]):
            sys.exit("wowsimcli spells failed (it needs the patched simulator, with spell_probe_local.go):\n%s"
                     % (done.stderr or done.stdout)[-1500:])
        with open(paths[1], encoding="utf-8") as handle:
            return json.load(handle)


def talent_strings(sim, cls):
    """One string per talent of the class with a single point in it alone."""
    layout = bench.talent_layout(sim, cls)
    out = []
    for tree, talents in enumerate(layout):
        for index in range(len(talents)):
            out.append("-".join("0" * index + "1" if t == tree else "" for t in range(3)))
    return out


def spell_keys(result):
    return {(p["id"], p["tag"], p["unit"]) for p in result["probes"]} if "probes" in result else {
        (s["id"], s["tag"]) for s in result["spells"]}


def gather(cli, sim, cls, setup, levels, client):
    """[(level, result, keys to compare or None for all)]: the plain character, and one character per
    talent that brings a spell of its own, of which only those spells count: a talent changes no
    number of a spell it does not bring this way."""
    singles = talent_strings(sim, cls)
    dumps = run_spells(cli, [build_request(cls, setup, max(LEVELS), talents) for talents in [""] + singles], False)
    plain = spell_keys(dumps[0])
    names, presses = {}, {}
    for dump in dumps:
        for spell in dump["spells"]:
            for group in (names, presses) if spell["pressable"] else (names,):
                group.setdefault(client.names.get(spell["id"]), set()).add(spell["id"])
    unlocking = [talents for talents, dump in zip(singles, dumps[1:]) if spell_keys(dump) - plain]
    preludes = {}
    for name, before in PRELUDES.items():
        for spell in names.get(name, ()):
            preludes[str(spell)] = sorted(presses.get(before, set()) - {spell})
    runs = [(level, talents) for level in levels for talents in [""] + unlocking]
    results = run_spells(cli, [build_request(cls, setup, level, talents) for level, talents in runs], True, preludes)
    out, baseline = [], set()
    for (level, talents), result in zip(runs, results):
        if not talents:
            baseline = spell_keys(result)
        out.append((level, result, None if not talents else spell_keys(result) - baseline))
    return out


# --- judging -------------------------------------------------------------------------------
# Differences that are explained, not faults. Each: class, spell name, a pattern for the field, the simulator's
# value over the client's (None: any), and why. A ratio that moves is no longer explained and is reported again.
MAGE_TUNING = ("server-side tuning of 2026-12-22 (us.forums.blizzard.com/en/wow/t/2457893), not in this client's rows; "
               "drop it with sim/mage/tuning_local.go once a client carries it")
ACCEPTED = [
    ("mage", "Pyroblast", "^hit amount$", 1.11, MAGE_TUNING),
    ("mage", "Fire Blast", "^amount$", 1.09, MAGE_TUNING),
    ("mage", "Fireball", "^hit amount$", 1.13, MAGE_TUNING),
    ("mage", "Scorch", "^amount$", 1.12, MAGE_TUNING),
    ("mage", "Arcane Missiles", "^tick amount$", 1.13, MAGE_TUNING),
    ("mage", "Arcane Blast", "^amount$", 1.14, MAGE_TUNING),
    ("mage", "Arcane Wrath", "^amount$", None, MAGE_TUNING + " (x1.19 on the base; its share of maximum mana is unchanged)"),
    ("paladin", "Judgement of Command", "^amount$", 0.5,
     "the seal's tooltip halves it ($/2;<id>s1) unless the target is stunned, and the probe's is not"),
    ("paladin", "Hammer of the Righteous", "^(amount|weapon damage share)$", None,
     "the row's 1 is a placeholder: the tooltip says three times the weapon's damage per second, which is the whole "
     "damage of the probe's 3.0 speed weapon"),
    ("warrior", "Execute", "^always hits$", None,
     "the always-hit flag is on the press; the damage comes from the server's 20647, which does not carry it"),
    ("hunter", "Explosive Trap", "always hits$", None,
     "the trap drops the hunter's hit before it rolls, so the probe's certain miss never reaches it; the burn is the ground's"),
    ("hunter", "Immolation Trap", "always hits$", None,
     "the trap drops the hunter's hit before it rolls, so the probe's certain miss never reaches it"),
    ("druid", "Lacerate", "^hit damage$", None,
     "the hit is a share of weapon damage with nothing flat, and the probe lists its zero; the share is compared"),
    ("warlock", "Hellfire", "^tick (damage|targets)$", None,
     "the client's channel burns the warlock (one target) and fires a second spell with the same points at every enemy; "
     "the simulator deals both from the channel, so only the enemies' ticks show (sim/warlock/client_values_local_test.go "
     "checks their amount)"),
]
# Spells whose damage cannot be compared: class, name or id -> why. Their cost and cooldown still are.
NOT_PROBED = {
    ("paladin", "Judgement"): "a dispatcher that needs a seal up; each Judgement of X is compared as its own spell",
    ("paladin", "Seal of Righteousness"): "the damage per swing is a server formula of weapon speed (measured on the beta, "
                                          "paladin/sor.go); the row's number is not used. Its judgement is compared",
    ("hunter", "Scorpid Poison"): "stacks five times and the pet keeps casting it, so the probe sees several stacks at once",
    ("priest", 1309598): "Shadow Word: Death's damage to the priest, a share of the hit",
    ("shaman", "Windfury Weapon"): "extra swings: the attack power bonus is not on a row the tooltip reaches",
    ("warrior", "Sweeping Strikes"): "copies another strike's damage; the row's 1 is a placeholder",
    ("warrior", "Blood Craze"): "heals a share of maximum health",
    ("warrior", "Deep Wounds"): "a share of the weapon's average damage, taken from the strike that crit",
    ("warlock", "Bane of Havoc"): "copies damage dealt to another target",
}
NOT_LEARNED = "registered below the level the client teaches it, so no real character has it there"
# Simulator id -> client row, where they are not the same spell. Holy Shield's three ranks, learned at 40, 50 and
# 60, carry the numbers of the client's ranks 2 to 4 under the ids of 1 to 3, and its block damage has ids of its
# own (paladin/holy_shield.go).
SAME_SPELL = {20925: 20927, 20927: 20928, 20928: 1239570, 20955: 20927, 20956: 20928, 20957: 1239570}
# Ids under which the simulator keeps the ranks learned after them as well (druid/lacerate.go).
COVERS_LATER_RANKS = {414644}


def accepted_reason(row, entries):
    for index, entry in enumerate(entries):
        cls, name, field, share, reason = entry
        if cls not in (None, row["class"]) or name not in (None, row["spell"]) or not re.search(field, row["field"]):
            continue
        found = ratio(row["sim"], row["client"])
        if share is not None and (found is None or abs(found - share) > 0.02 * share):
            continue
        return index, reason
    return None, None


def compared_rank(client, cls, spell, level, registered):
    """The client spell whose numbers this one should have at this level, or None when a character of this
    level has not learned it. The simulator keeps one id for all ranks of some spells (a warrior's), and
    registers each rank under its own for others."""
    chain = client.learn_chains(cls).get(spell, [])
    if client.learned_at(spell) <= level and spell not in COVERS_LATER_RANKS:
        return spell
    if any(other != spell and other in registered for other in chain):
        return None
    known = [other for other in chain if client.learned_at(other) <= level]
    return known[-1] if known else None


def cast_of(pressed, siblings):
    """What pressing costs. A next-swing attack is two spells in the simulator: the press that queues it, and
    the swing, which carries the cost and the cooldown."""
    swing = next((s for s in siblings if s["cost"]), None)
    return dict(swing, gcdMs=pressed["gcdMs"]) if swing and not pressed["cost"] else pressed


def richest(results):
    """{(spell, tag, level): the most effects any of a class's characters got out of it}. A bear's attack cast
    by a character out of form does less than it should, so check_result listens to the best one only."""
    best = {}
    for level, result, keys in results:
        for probe in result["probes"]:
            if keys is None or (probe["id"], probe["tag"], probe["unit"]) in keys:
                key = (probe["id"], probe["tag"], level)
                best[key] = max(best.get(key, -1), effects(probe))
    return best


def effects(probe):
    return -1 if probe.get("error") else len((probe.get("inputs") or {}).get("low", ()))


def check_result(cls, level, result, keys, client, report, best=None, helpers=False):
    """Compare one probed character and add what was found to the report. A spell already compared at this
    level (in another spec's run) is not looked at again. Pressed spells and helpers go in two passes: a helper
    whose damage was compared as part of a pressed spell needs no comparison of its own."""
    dumped = {(s["id"], s["tag"]): s for s in reversed(result["spells"])}
    player = result["probes"][0]["unit"] if result["probes"] else ""
    probes = {(p["id"], p["tag"], p["unit"]): p for p in reversed(result["probes"])}
    pressed = {key for key, static in dumped.items() if static["pressable"]}
    pressed_ids = {spell for spell, _ in pressed}
    registered = {s["id"] for s in result["spells"] if (s["id"], s["tag"]) not in pressed}
    borrowed = {SAME_SPELL[own] for own in registered & set(SAME_SPELL)}
    every_id = {s["id"] for s in result["spells"]}
    for key, probe in sorted(probes.items()):
        spell, tag, unit = key
        press = unit == player and (spell, tag) in pressed
        done = (cls, spell, tag, level)
        if press == helpers or (keys is not None and key not in keys) or done in report["done"] or (
                best and effects(probe) < best[(spell, tag, level)]):
            continue
        report["seen"].add((cls, spell))
        row = SAME_SPELL.get(spell, spell)
        name = client.names.get(row, "")

        def skip(reason):
            report["skipped"].setdefault((cls, name or "?", reason), {}).setdefault(spell, set()).add(level)

        if row not in client.one["SpellMisc"]:
            skip("the client has no spell with this id")
            continue
        source = compared_rank(client, cls, row, level, every_id)
        if source is None:
            skip(NOT_LEARNED)
            continue
        if not press and unit == player and (spell in pressed_ids or (cls, spell, level) in report["paired"]):
            continue    # compared with the pressed spell
        siblings = [k for k in probes if k[0] == spell and k[2] == unit and k[:2] not in pressed] if press else []
        fields = []
        if press:
            fields += compare_cast(client.cast(source, result["baseMana"]), cast_of(
                dumped[(spell, tag)], [dumped[k[:2]] for k in siblings if k[:2] in dumped]))
        reason = NOT_PROBED.get((cls, name)) or NOT_PROBED.get((cls, spell)) or (
            "the probe's cast broke off (%s)" % probe["error"].split("\n")[0][:200] if probe.get("error") else None)
        if reason:
            skip(reason)
            if probe.get("error") and (cls, name) not in NOT_PROBED and (cls, spell) not in NOT_PROBED:
                continue    # another spec of the class may manage it
            got = want = ()
        else:
            got, want = observed_parts(probe, unit != player), client.components(source, level)
            for other in siblings:
                got = got or observed_parts(probes[other])
            if any(p["unit"] for p in got):
                skip("deals damage through a summoned creature, whose own numbers are on the server")
                got = [p for p in got if not p["unit"]]
            if spell != row:
                want = [p for p in want if p["kind"] == "damage"]
        named = {part["id"] for part in want}
        # A seal or a shield deals nothing when pressed: its proc and its judgement are spells of their own here,
        # compared under their own ids.
        elsewhere = [part for part in want if press and part["id"] != source and part["id"] in registered
                     and part["id"] not in {p["id"] for p in got}
                     or press and part["id"] == source and source in borrowed]
        want = [part for part in want if part not in elsewhere]
        if unit == player:
            for part in got:
                if part["id"] != spell and part["id"] not in named and (part["low"] or part["weapon"]):
                    report["also"].setdefault((cls, name, client.names.get(part["id"], "?"), part["id"]), set()).add(level)
        if reason:
            pass
        elif not want and not got:
            report["plain" if press else "helper"].add((cls, spell))
        elif not want and not elsewhere:
            skip("the simulator deals %s, the client's rows hold no number for it" % " and ".join(
                sorted({("ticks of " if p.get("ticks") else "") + p["kind"] for p in got})))
        elif not got and not press:
            skip("registered as a helper that deals nothing when cast by itself")
        else:
            report["compared"].add((cls, spell))
            report["sources"] |= {(cls, source)} | {(cls, part["id"]) for part in list(want) + elsewhere}
            report["paired"] |= {(cls, part["id"], level) for _, part in pair_parts(want, got)[0]}
            fields += compare_parts(want, got, client.stated_ap(source), spell)
            for part in got:
                if part["ap"] and not part["weapon"] and not client.stated_ap(source):
                    report["ap"].setdefault((cls, name, round(part["ap"], 4)), set()).add(level)
        if press:
            report["sources"].add((cls, source))
        report["done"].add(done)
        for field, sim, wanted in fields:
            report["rows"].append({"class": cls, "spell": name, "id": spell, "tag": tag, "source": source,
                                   "rank": client.rank(source), "level": level, "field": field, "sim": sim, "client": wanted})


def unseen_ranks(client, report, levels):
    """[(class, name, [(id, level learned)])]: learned ranks of a spell the simulator has that no probed level met."""
    out = {}
    for cls, spell in sorted(report["sources"]):
        for other in client.learn_chains(cls).get(spell, ()):
            if (cls, other) not in report["sources"] and client.learned_at(other) <= max(levels):
                out.setdefault((cls, client.names.get(spell, "")), {})[other] = client.learned_at(other)
    return [(cls, name, sorted(ids.items(), key=lambda i: i[1])) for (cls, name), ids in sorted(out.items())]


def merged(rows):
    """The same difference seen by several specs, talents or levels as one row with its levels."""
    out = {}
    for row in rows:
        key = (row["class"], row["spell"], row["id"], row["rank"], row["field"], shown(row["sim"]), shown(row["client"]))
        out.setdefault(key, dict(row, levels=set()))["levels"].add(row["level"])
    return sorted(out.values(), key=lambda r: (r["class"], r["spell"], r["id"], r["field"], min(r["levels"])))


def table(rows, reason=False):
    lines = ["| Class | Spell | Id | Rank | Level | Field | Simulator | Client | Difference |" + (" Why |" if reason else ""),
             "|---|---|---|---|---|---|---|---|---|" + ("---|" if reason else "")]
    for r in rows:
        lines.append("| %s | %s | %s | %s | %s | %s | %s | %s | %s |" % (
            r["class"], r["spell"], "%d%s" % (r["id"], " as %d" % r["source"] if r.get("source", r["id"]) != r["id"] else ""), r["rank"].replace("Rank ", ""),
            ",".join(str(x) for x in sorted(r["levels"])), r["field"], shown(r["sim"]), shown(r["client"]),
            difference(r["sim"], r["client"])) + (" %s |" % r["reason"] if reason else ""))
    return lines


def new_report():
    return {"rows": [], "seen": set(), "done": set(), "compared": set(), "plain": set(), "helper": set(),
            "skipped": {}, "ap": {}, "also": {}, "sources": set(), "paired": set()}


def render(report, build, accepted=None, unseen=()):
    """(Markdown lines, number of unexplained mismatches)."""
    accepted = ACCEPTED if accepted is None else accepted
    open_rows, explained, used = [], [], set()
    for row in merged(report["rows"]):
        index, reason = accepted_reason(row, accepted)
        if reason:
            used.add(index)
            explained.append(dict(row, reason=reason))
        else:
            open_rows.append(row)
    lines = ["# Simulator against client data %s" % build, "",
             "%d spells registered, %d compared, %d deal nothing on either side (cast fields only), %d mismatches, %d accepted." % (
                 len(report["seen"]), len(report["compared"]), len(report["plain"] - report["compared"]),
                 len(open_rows), len(explained)), "", "## Mismatches", ""]
    lines += table(open_rows) if open_rows else ["None."]
    lines += ["", "## Accepted differences", ""]
    lines += table(explained, True) if explained else ["None."]
    lines += ["", "## Not probed", ""]
    for (cls, name, reason), ids in sorted(report["skipped"].items()):
        # Another spec or level may have compared it after all.
        met = {spell for owner, spell in report["sources"] if owner == cls}
        done = {(d[1], d[3]) for d in report["done"] if d[0] == cls and (cls, d[1]) in report["compared"] | report["plain"]}
        ids = [i for i, at in ids.items() if not at <= {level for spell, level in done if spell == i}
               and not (reason == NOT_LEARNED and i in {spell for spell, _ in done} | met)
               or (cls, name) in NOT_PROBED or (cls, i) in NOT_PROBED]
        if not ids:
            continue
        lines.append("- %s, %s (%s): %s" % (cls, name, ", ".join(str(i) for i in sorted(ids)), reason))
    lines += ["", "## Learned ranks no probed level met", ""]
    for cls, name, ranks in unseen:
        lines.append("- %s, %s: %s" % (cls, name, ", ".join("%d (level %d)" % pair for pair in ranks)))
    lines += ["", "## Set off by the cast, not named by the client's row", ""]
    for (cls, name, other, spell), _ in sorted(report["also"].items()):
        lines.append("- %s, %s: %s (%d)" % (cls, name, other, spell))
    lines += ["", "## Attack power coefficients the client does not state", ""]
    for (cls, name, value), ranks in sorted(report["ap"].items()):
        lines.append("- %s, %s: %s" % (cls, name, shown(value)))
    probed = {cls for cls, _ in report["seen"]}
    stale = [entry for index, entry in enumerate(accepted) if index not in used and (entry[0] is None or entry[0] in probed)]
    if stale:
        lines += ["", "## Accepted entries that explain nothing any more", ""]
        lines += ["- %s, %s: %s" % entry[:3] for entry in stale]
    return lines, len(open_rows)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--sim", required=True, help="patched simulator checkout with a built wowsimcli")
    parser.add_argument("--class", dest="classes", default=",".join(sorted(SETUPS)))
    parser.add_argument("--levels", help="levels to compare (default %s, and then those at which a rank not met yet is learned)"
                        % ",".join(str(x) for x in LEVELS))
    parser.add_argument("--jobs", type=int, default=2, help="simulator processes at once, one thread each")
    parser.add_argument("--out", help="write the report here as well")
    args = parser.parse_args()
    cli = next((p for p in (os.path.join(args.sim, "wowsimcli.exe"), os.path.join(args.sim, "wowsimcli")) if os.path.exists(p)), None)
    if not cli:
        parser.error("no wowsimcli in %s: build it first" % args.sim)
    classes = [c.strip() for c in args.classes.split(",") if c.strip()]
    for cls in classes:
        if cls not in SETUPS:
            parser.error("unknown class %s" % cls)
    levels = sorted(int(x) for x in args.levels.split(",")) if args.levels else list(LEVELS)
    client = Client.load(bench.CLIENT_CSV)
    report = new_report()
    with ThreadPoolExecutor(max_workers=max(args.jobs, 1)) as pool:
        def probe(work):
            by_class = {}
            for cls, results in pool.map(lambda job: (job[0], gather(cli, args.sim, *job, client)), work):
                by_class.setdefault(cls, []).extend(results)
            for cls, results in by_class.items():
                best = richest(results)
                for helpers in (False, True):
                    for level, result, keys in results:
                        check_result(cls, level, result, keys, client, report, best, helpers)

        probe([(cls, setup, levels) for cls in classes for setup in SETUPS[cls]])
        if not args.levels:
            # The simulator keeps one id for all ranks of some spells: those are met only at their own levels.
            more = {}
            for cls, _, ranks in unseen_ranks(client, report, levels):
                more.setdefault(cls, set()).update(at for _, at in ranks if at > 1 and at not in levels)
            probe([(cls, setup, sorted(more[cls])) for cls in classes if more.get(cls) for setup in SETUPS[cls]])
    lines, open_count = render(report, client.build, unseen=unseen_ranks(client, report, levels))
    text = "\n".join(lines) + "\n"
    if args.out:
        with open(args.out, "w", encoding="utf-8", newline="\n") as handle:
            handle.write(text)
    sys.stdout.reconfigure(encoding="utf-8")
    print(text)
    sys.exit(1 if open_count else 0)


if __name__ == "__main__":
    main()
