# Stat priority sources (WoW Forever levelling builds)

Read 2026-12-07. The `stats:` line in each order file is the decision; this file records what
the guides said. Each section is one research pass: the lines it proposed, then its notes. Where
a `stats:` line differs from the proposal here, the decision took the cautious side: a list was
cut at a weakly supported step, or a disputed pair was written as a tie (`=`).

## What decides an order

The gear addon that shares these lines scores items with simulated weights, so the two sources are
weighed the same way in both addons:

1. Damage the simulator measures (Strength against Agility for a damage build; Intellect where a
   talent turns it into damage): the simulator is evidence as good as the guides. Where it
   contradicts most guides, write a tie.
2. What the simulator cannot see (it fights one target once: no Spirit, Stamina, Intellect as mana,
   tank defences or healing): the guides decide.
3. Guides split: a tie or a shorter list. A tie claims nothing about its pair.

## Second pass, 2026-12-22

Disputed pairs only, again through a summarising fetch (second-hand). Conquest Capped and WoW
Handbook refused fetches, so their votes below are the 2026-12-07 readings. This pass replaces the
older section's conclusion for the builds it names; talent levels are counted from our order files.

```text
druid_feral: Agility = Strength > Stamina (was Agility > Strength > Stamina)
  Agility first: Timesaver, stillsixty, Classic WoW Forever, Forever Upgrades, Conquest Capped.
  Strength first: games.gg, foreverspec. Tied: Warcraft Tavern.
  Simulator, Strength as a share of Agility: 1.35 / 1.30 / 1.12 / 0.99 / 0.91 at 20/30/40/50/60.
  That includes Heart of the Wild's 10% Strength from 20, which our order takes at 50 to 54; without
  it about 1.23 / 1.18 / 1.02 at 20/30/40 (arithmetic, not simulated again). Strength is 2 attack
  power; Agility is 1, in Cat Form only, plus crit. Rule 1: a tie.

hunter_beast_mastery: Agility > Intellect = Stamina (was Agility > Intellect). The closest call.
  Intellect second: Warcraft Tavern, Timesaver, foreverspec, Classic WoW Forever, WoW Handbook;
  Forever Upgrades in a list it does not call a ranking. Stamina second: stillsixty, Fextralife,
  wowforeverclasses, RankedBoost to level 40.
  foreverspec and Classic WoW Forever name Careful Aim as the reason, which our order reaches at 46
  to 50; before it Intellect is mana. Stamina over Spirit: only Warcraft Tavern disagrees.
  Marksmanship keeps its line: it has Careful Aim by 19 and no levelling list puts Stamina second.

mage_fire: Intellect > Stamina = Spirit (was Intellect > Spirit)
  Stamina first: Warcraft Tavern, Classic WoW Forever (no Spirit); Gamingcy and Fextralife, written
  around Frost. Spirit first: stillsixty, Conquest Capped; Timesaver and foreverspec list Spirit and
  leave Stamina out.

paladin_protection: Stamina > Intellect = Strength (was Stamina > Intellect > Strength)
  Intellect first: PC Games, Warcraft Tavern, foreverspec, wow.gg (reads like a level 60 list).
  Strength first: stillsixty, Classic WoW Forever, The Forever Log. The older note that no
  levelling guide reverses Intellect over Strength no longer holds.

priest_holy: Intellect = Spirit > Stamina (was Intellect > Spirit > Stamina)
  Intellect first: foreverspec, Warcraft Tavern, Fextralife, WoW Handbook. Spirit first: Classic
  WoW Forever (Holy page), Timesaver with Maxroll (near-identical wording, one voice), Conquest
  Capped. Spiritual Guidance turns Spirit into healing and spell damage from 33 to 37.

warlock_demonology: Stamina = Intellect > Spirit (had no line)
  Stamina first: foreverspec, Fextralife, Conquest Capped, stillsixty. Intellect first: Warcraft
  Tavern, Classic WoW Forever (same author as foreverwow, one voice). Pages written for Demonology
  are split, so a tie. Intellect over Spirit 4 to 2, one tie; Stamina over Spirit 4 to 1, one tie.

Checked and kept: druid_feral_bear, druid_balance, druid_restoration, mage_frost, paladin_holy,
  paladin_retribution, priest_shadow, both rogues, all three shamans, warlock_affliction, arms,
  fury, warrior_protection, hunter_marksmanship.
  Bear: Method's 11 December weights are Stamina 0.87, Agility 0.56, Strength 0.49, the reverse of
  its Strength over Agility on 1 December, so second place stays open.
  Affliction: guides now put Spirit third (Intellect over Spirit 5 to 2, Stamina over Spirit 4 to 2,
  one tie each). The line stops at two on purpose: pages written for Affliction are split on Spirit.
```

## druid

```text
druid_feral: Agility > Strength > Stamina
druid_feral_bear: Stamina > Agility > Strength
druid_balance: Intellect > Spirit
druid_restoration: none

Notes (read 2026-12-07). Every page was read through a summarising fetch, so quoted orders are
second-hand; nothing below was checked in the client. "Levelling" means the page gives the order
for levelling; "level 60" or "unlabelled" orders were used only as leads.

druid_feral (cat)
  Levelling orders, attributes only:
    games.gg, Larc, updated 2026-11-25: Strength > Agility = Stamina > Intellect > Spirit
      https://games.gg/world-of-warcraft/guides/wow-forever-druid-leveling-guide/
    Conquest Capped, Kir, updated 2026-11-26: Agility, then Strength and Stamina, then a little
      Spirit and Intellect (one list for Cat and Bear)
      https://conquestcapped.com/guides/wow-forever/wow-forever-druid-leveling/
    Timesaver, Sam Okonkwo (reviewed by Lovebh), updated 2026-12-05: Agility > Strength (after
      weapon DPS, before attack power); says 1 Agility = 1 attack power in Cat Form plus crit,
      1 Strength = 2 attack power
      https://timesaver.gg/guides/wow-forever/druid/feral
    Leprestore, Graham Smith, updated 2026-12-05: Agility, Stamina (after weapon damage; Strength
      not named for levelling; its level 60 line has Agility before Strength)
      https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-feral-druid-guide-best-builds-rotation-tanking-race-professions/
    Warcraft Tavern, Luxrah, no date: Strength / Agility (tied, with attack power), then
      Stamina / Intellect / Spirit (tied); one list for cat and bear
      https://www.warcrafttavern.com/forever/guides/druid-leveling/
    Zockify, no author, updated 2026-11-26: Strength and Agility, Stamina for hard pulls
      https://www.zockify.com/forever/druid/leveling/
      (wowforeverguides.com, Harenil, 2026-11-09, repeats this and credits Zockify: same voice)
    Grindnstrat, Aaron, 2026-11-04: Agility > Strength > Stamina > Spirit > Intellect. Its
      Strength figure (1 attack power, 2 in Bear Form) differs from Timesaver, Method and
      Warcraft Tavern (2 per point), so it may carry older data; weak voice.
      https://grindnstrat.com/?p=9781
  Not usable: wowcarry (John Langan, 2026-12-02; Strength and Agility named, unranked,
    unlabelled); Method levelling page (BirraGzeeZ, 2026-11-29; the summary says it asks for
    Intellect and Spirit pieces for Feral, which no other guide says; treated as an outlier or a
    misread); Guided.news, wowforever.gg, Kami Labs (no stat advice).
  Level 60 leads: Timesaver stats page (Agility and Strength "equal", Agility listed first);
    wowforeverguides.com stats page (Decarebia, 2026-12-04, credits Swing Timer, Method and
    Wowhead authors): Agility > Strength; Method Feral DPS (Aprikat, 2026-12-02): no order.
  Agility vs Strength: Agility first 3 (Conquest Capped, Timesaver, Grindnstrat), Strength first
    1 (games.gg; 2 if Zockify's wording order counts), tied 1 (Warcraft Tavern). Leprestore
    leans Agility.
  Strength vs Stamina: Strength first in games.gg, Grindnstrat, Warcraft Tavern, Zockify and
    (by wording) Conquest Capped; none the other way.
  Agility vs Stamina: Agility first 5; games.gg ties them.
  Intellect vs Spirit: split (games.gg Intellect first; Conquest Capped and Grindnstrat Spirit
    first), so the list stops at Stamina.
  Non-attribute stat put first: weapon DPS (games.gg, Timesaver, Leprestore, Guided.news,
    Zockify, Conquest Capped all say form damage scales with the weapon).

druid_feral_bear
  Bear-specific:
    Leprestore (same page as above), levelling: Stamina first, then armor and dodge
    Zockify levelling page: armor and Stamina gear (no other attribute)
    Timesaver Feral page: Stamina becomes the top stat when tanking (not labelled levelling;
      its stats page is level 60)
  Shared Feral levelling lists that do not separate Bear: Conquest Capped (Agility, Strength and
    Stamina), Warcraft Tavern (Strength / Agility, then Stamina), Grindnstrat (Agility > Strength
    > Stamina). Conquest Capped adds that Strength and spell power suit big Bear pulls.
  Level 60 leads: Method Feral tank, Perseis, 2026-12-01: Stamina and armor strongest; weights
    Stamina 1.02 > Strength 0.42 > Agility 0.34; Intellect and Spirit unimportant
    https://www.method.gg/wow-forever/class-guides/feral-tank-druid/bis-gear-and-stats
    wowforeverguides.com stats page: Stamina, Defense, Armor, Agility, Dodge. Conquest Capped
    tank gear page (Kir, 2026-12-01): armor, Stamina and Defense first. Warcraft Tavern Feral
    page: Defense, Dodge, Armor, Stamina.
  Stamina first: 3 independent bear-specific voices (Leprestore, Zockify, Timesaver) plus every
    level 60 lead; 3 shared lists put it after the damage attributes but none of those is
    written for tanking.
  UNSURE: second and third place. No levelling guide ranks Agility against Strength for Bear.
    Agility > Strength is carried over from the shared Feral lists (Conquest Capped, Grindnstrat,
    Timesaver; Warcraft Tavern ties them); Method's level 60 bear weights say Strength >
    Agility (1 voice). Only "Stamina first" is firm; if a one-attribute list is allowed, cut to
    Stamina.
  Non-attribute stat put first: armor (alongside Stamina) in Leprestore, Zockify, Method,
    Conquest Capped.

druid_balance
  Levelling:
    Warcraft Tavern levelling page (Luxrah): Intellect, then Stamina / Spirit (tied), after spell
      damage
    Zockify levelling page: Intellect, then Spirit, after spell damage
      (wowforeverguides.com, Decarebia, 2026-11-09, credits Zockify and Warcraft Tavern: no new
      voice)  https://wowforeverguides.com/leveling/druid/balance
    wowforever.gg, no author, 2026-11-26: spell damage and Intellect (Spirit not named)
      https://wowforever.gg/en/builds/druid-balance-leveling/
    Timesaver Balance, Sam Okonkwo, updated 2026-12-05: Spirit (with spell power) first;
      Intellect and Stamina much less
      https://timesaver.gg/guides/wow-forever/druid/balance/stats
    wowcarry (unlabelled): casting damage, Intellect, mana recovery
    Method levelling page: spell damage only
  Level 60 leads: Timesaver Intellect > Spirit > Stamina; Method Balance (Shantie, 2026-11-30)
    Intellect > Mp5 > Spirit; wow.gg (Fouren, 2026-11-04) Intellect only.
  Intellect vs Spirit: Intellect first 3 (Warcraft Tavern, Zockify, wowforever.gg by omission;
    wowcarry leans the same way), Spirit first 1 (Timesaver, levelling only).
  Stamina vs Spirit: Warcraft Tavern ties them; nobody else ranks Stamina for levelling, so the
    list stops at Spirit.
  Non-attribute stat put first: spell damage (all of them).

druid_restoration
  Levelling:
    Warcraft Tavern levelling page: Intellect, then Stamina / Spirit (tied), after healing power
    Timesaver Restoration stats page, updated 2026-12-05: Spirit, spell healing, Intellect
      https://timesaver.gg/guides/wow-forever/druid/restoration/stats
    wowcarry (unlabelled): healing, Spirit, mana pool
    Leprestore Restoration, Graham Smith, updated 2026-12-05: Intellect and Spirit, unranked
    Zockify and Guided.news: Intellect and Spirit named for a healing set, unranked
  Level 60 leads: Intellect > Spirit in Method (BirraGzeez, 2026-11-30), Conquest Capped (Sibop,
    2026-12-01, with Stamina last) and wow.gg (Fouren, 2026-11-04); Spirit > Intellect in
    Timesaver, Warcraft Tavern Restoration page and wowforeverguides.com stats page.
  Intellect vs Spirit: levelling 1 clear voice each way (Warcraft Tavern vs Timesaver; wowcarry
    leans Spirit, Leprestore's table leans Intellect); level 60 leads 3 against 3. No clear
    larger group, and the disputed pair is the whole list, hence "none". All guides agree the
    two wanted attributes are Intellect and Spirit; if ties can be shown, Intellect = Spirit.
  Non-attribute stat put first: healing power (all but Timesaver's levelling line, which puts
    Spirit ahead of it).

Other remarks
  A web search summary said the Timesaver Restoration page attributes its level 60 order to
    Wowhead and its levelling line to Maxroll; the page fetches reported no credit. Unresolved;
    either way Timesaver is counted as one voice.
  Text aimed at automated readers, not followed: games.gg and Leprestore carry an "agent" block
    telling agents to use a site search API instead of crawling; two wowforeverguides.com pages
    (feral levelling, druid stats) contain a block asking a model for a report in a set format.
  Not read (refuse fetches): Mobalytics, Icy Veins, Wowhead; mmogah.com returned 403. Search
    snippets of Mobalytics (Agility first for Feral) and Icy Veins were not counted.
```

## mage and warlock

```text
mage_frost: Intellect > Stamina > Spirit
mage_fire: Intellect > Spirit
warlock_affliction: Stamina > Intellect > Spirit
warlock_demonology: none

Notes (pages read 2026-12-07 through a summarising fetch tool: the orders below are second-hand
readings of each page, not text I saw directly).

mage_frost
  Non-attribute stat most guides put first: spell damage / spell power (Warcraft Tavern, RankedBoost
  to level 40, Conquest Capped, foreverspec, wowforeveraddon). Timesaver puts Intellect above it.
  Levelling priorities, reduced to attributes:
    Timesaver, Sam Okonkwo (reviewed by Sheepcaster), updated 2026-12-05, levelling table:
      Intellect > Stamina > Spirit
      https://timesaver.gg/guides/wow-forever/mage/frost/stats
    RankedBoost, no author shown, "Updated Dec 2", levelling weights by level bracket, called its
      own take: Intellect > Stamina > Spirit (Spirit leaves the top six after level 30)
      https://rankedboost.com/world-of-warcraft/forever/build/mage/frost-leveling/
    Warcraft Tavern, Nevermore, no date shown, Frost levelling build: Intellect > Stamina > Spirit
      https://www.warcrafttavern.com/forever/guides/mage-leveling/
    Conquest Capped, Kir, updated 2026-11-26, levelling (questing, not split by tree):
      Intellect > Spirit > Stamina (for AoE farming it says Intellect and Stamina first)
      https://conquestcapped.com/guides/wow-forever/wow-forever-mage-leveling/
    foreverspec.com, Geery, updated 2026-11-13, levelling: Intellect > Spirit, Stamina not listed
      (credits several guides in general, none for the stat order)
      https://foreverspec.com/classes/mage/frost/
  No ranked attribute order: ExpCarry (editorial team, 2026-12-04; lists Intellect, Spirit, Stamina
    but not as a ranking), wowforeveraddon.com (2026-11-11; spell power then Intellect only),
    Method (Celz, 2026-11-29; spell power only), wowcarry (John Langan; declines to rank),
    Kami Labs, wowforever.gg, wowforeverguides.com (none), Timesaver mage levelling page (none).
  Disagreement: Stamina above Spirit 3 (Timesaver, RankedBoost, Warcraft Tavern) against 1
    (Conquest Capped). Intellect first of the three: 5 against 0.
  Level 60 lead only: Timesaver level 60 has Intellect > Spirit > Stamina.

mage_fire
  Non-attribute stat most guides put first: spell damage / spell power (Timesaver, Warcraft Tavern,
  Conquest Capped, foreverspec); crit sits between it and Intellect in Timesaver and foreverspec.
  Levelling priorities, reduced to attributes:
    Timesaver, Sam Okonkwo (reviewed by Sheepcaster), updated 2026-12-05, levelling table:
      Intellect > Spirit, Stamina not listed
      https://timesaver.gg/guides/wow-forever/mage/fire/stats
    Warcraft Tavern, Nevermore, no date shown, Fire levelling build: Intellect > Stamina > Spirit
      https://www.warcrafttavern.com/forever/guides/mage-leveling/
    Conquest Capped, Kir, updated 2026-11-26, levelling (questing, not split by tree):
      Intellect > Spirit > Stamina
      https://conquestcapped.com/guides/wow-forever/wow-forever-mage-leveling/
    foreverspec.com, Geery, updated 2026-11-13, levelling: Intellect > Spirit, Stamina not listed
      https://foreverspec.com/classes/mage/fire/
  No ranked attribute order: LepreStore (Graham Smith, updated 2026-11-05, written before launch:
    Intellect named, "enough" Stamina, Spirit as a helper), Kami Labs, wowforever.gg,
    classicwowforever.com, topbuilds.gg, wowcarry, ExpCarry, Method (none for Fire).
  Not readable: overgear.com Fire page (403); RankedBoost has no Fire levelling page.
  Disagreement: Intellect above Spirit 4 against 0. Stamina's place: above Spirit 1 (Warcraft
    Tavern), below Spirit 1 (Conquest Capped), not listed 2. So the list stops at two and leaves
    Stamina out.
  Level 60 lead only: Timesaver level 60 has Intellect > Spirit > Stamina.

warlock_affliction
  Non-attribute stat every ranked guide puts first: spell power / Shadow damage.
  Levelling priorities, reduced to attributes:
    Conquest Capped, Kir, updated 2026-11-26, levelling page (not split by tree, not labelled by
      level): Stamina > Intellect > Spirit
      https://conquestcapped.com/guides/wow-forever/wow-forever-warlock-leveling/
    RankedBoost, no author shown, updated 2026-11-28, levelling weights by bracket, its own take:
      Stamina > Intellect > Spirit (Spirit is listed only at levels 1 to 10)
      https://rankedboost.com/world-of-warcraft/forever/build/warlock/affliction-leveling/
    foreverspec.com, Geery, updated 2026-11-13, levelling: Stamina = Spirit (one slot) > Intellect
      https://foreverspec.com/classes/warlock/affliction/
    Warcraft Tavern, Zephan, no date shown, Affliction levelling build: Spirit/Intellect (one slot,
      Spirit named first) > Stamina
      https://www.warcrafttavern.com/forever/guides/warlock-leveling/
    wowforeveraddon.com, no author named, updated 2026-11-11, levelling guide (list not labelled by
      level): Intellect > Spirit, Stamina not listed
      https://www.wowforeveraddon.com/guides/warlock-leveling-guide/
    Timesaver, Sam Okonkwo (reviewed by Strain), updated 2026-12-05, levelling: names Intellect and
      Spirit gear, unranked, Stamina not mentioned
      https://timesaver.gg/guides/wow-forever/warlock/affliction/stats
  No ranked attribute order: ExpCarry (lists Intellect, Stamina, Spirit and says not to use one
    static list), Method (Roguery; spell damage only), wowcarry, guided.news, allthings.how,
    wowforever.gg, wowforeverguides.com, Kami Labs, games.gg (credits Warcraft Tavern for talents).
  Disagreements:
    Stamina against Intellect: Stamina first 3 (Conquest Capped, RankedBoost, foreverspec),
      Intellect first 1 (Warcraft Tavern).
    Intellect against Spirit: Intellect first 3 (Conquest Capped, RankedBoost, wowforeveraddon),
      Spirit first 1 (foreverspec), same slot 1 (Warcraft Tavern). This is the weaker step; a
      cautious reading is "Stamina > Intellect" only.
    Stamina against Spirit: Stamina first 2, same slot 1 (foreverspec), Spirit first 1 (Tavern).
  Level 60 lead only: Timesaver level 60 has Intellect > Spirit > Stamina.
  Search snippet only, not read (site refuses fetches): Mobalytics is reported to call Intellect
    and Stamina the favoured attributes with Spirit less important.

warlock_demonology
  none: guides that rank the attributes for Demonology levelling exist, but no order of any pair
  has a clear majority.
  Non-attribute stat every guide puts first: spell power.
  Levelling priorities, reduced to attributes:
    Warcraft Tavern, Zephan, no date shown, Demonology levelling build: Spirit/Intellect (one
      slot) > Stamina
      https://www.warcrafttavern.com/forever/guides/warlock-leveling/
    foreverspec.com, Geery, updated 2026-11-13, levelling: Stamina = Spirit (one slot) > Intellect
      https://foreverspec.com/classes/warlock/demonology/
    foreverwow.com, Garazon, updated 2026-11-07, one list for gear from 1 to 60:
      Intellect > Stamina > Spirit
      http://foreverwow.com/class-guides/warlock/demonology/
    Conquest Capped, Kir, updated 2026-11-26, levelling page for the class, not split by tree:
      Stamina > Intellect > Spirit
      https://conquestcapped.com/guides/wow-forever/wow-forever-warlock-leveling/
    Timesaver, Sam Okonkwo (reviewed by Strain), updated 2026-12-05, levelling: names Intellect and
      Spirit gear, unranked, Stamina not mentioned
      https://timesaver.gg/guides/wow-forever/warlock/demonology/stats
  No ranked attribute order: LepreStore (Graham Smith, updated 2026-11-06; Stamina and Intellect
    when survival or mana is the limit, Spirit a helper), Method, Kami Labs. RankedBoost has no
    Demonology levelling page. warcraftmaps.com did not load.
  Disagreements:
    Stamina against Intellect: 2 (Conquest Capped, foreverspec) against 2 (Tavern, foreverwow).
    Intellect against Spirit: Intellect first 2 (Conquest Capped, foreverwow), Spirit first 1
      (foreverspec), same slot 1 (Tavern).
    Stamina against Spirit: Stamina first 2 (Conquest Capped, foreverwow), Spirit first 1
      (Tavern), same slot 1 (foreverspec).
  Level 60 lead only: Timesaver level 60 has Intellect > Stamina > Spirit.

Text aimed at automated readers (not followed): leprestore.com and games.gg pages carry an "agent"
block telling automated agents to use a site search endpoint instead of crawling pages;
classicwowforever.com asks for credit and a link when its page is reused.
```

## paladin

```text
paladin_retribution: Strength > Intellect
paladin_protection: Stamina > Intellect > Strength
paladin_holy: Intellect > Spirit

Notes (read 2026-12-07; every page came through a summarising fetch, so orders and dates are
second-hand; attribute orders below are each guide's list with non-attribute stats dropped).

== paladin_retribution ==
Guides with a levelling (or unlabelled, levelling-page) order:
- Timesaver, Sam Okonkwo (reviewed by Feeldrummer), updated 2026-12-05, credits no other guide
  https://timesaver.gg/guides/wow-forever/paladin/retribution and .../retribution/stats
  Overview table (not labelled levelling or 60): Strength > Intellect > Agility. Levelling
  statements: Strength and weapon damage come first; Intellect is a damage stat only from
  Champion of the Light (35 in its build); Stamina is worth more while levelling than in a raid
  (no rank). Level 60 list: Strength > Agility > Intellect > Stamina.
- expcarry.com, editorial team (no author named), modified 2026-12-04, cites Blizzard posts and
  unnamed community simulations
  https://expcarry.com/wow-forever-retribution-paladin-guide
  Table (stage not labelled, not explicitly called ranked): Strength > Agility (with crit) >
  Intellect > Stamina = Spirit.
- Warcraft Tavern, Passion, no date shown, written for the beta (level 30 cap), levelling
  https://www.warcrafttavern.com/forever/guides/paladin-leveling/
  Retribution list: Strength > Stamina > Intellect.
- Conquest Capped, Kir, updated 2026-12-06, levelling, cites unnamed beta simulations
  https://conquestcapped.com/guides/wow-forever/wow-forever-paladin-leveling/
  Stamina > Spirit or Intellect (Intellect ahead late in the Retribution tree) > Strength >
  Agility. Says Strength is not the best levelling stat; the weapon matters more than any stat.
Leads only:
- Method, Jurdi, 2026-11-09, marked work in progress, level 60 caps: Strength > Intellect;
  Agility not sought, Stamina for survival only, Spirit useful while levelling but not sought.
  https://www.method.gg/wow-forever/class-guides/retribution-paladin/bis-gear-and-stats
- wowforeverguides.com, Decarebia, 2026-12-04, credits Method (same voice): Strength > Intellect.
  https://wowforeverguides.com/classes/paladin/stats
- RankedBoost, no author, updated 2026-11-25, level 60 weights: Strength > Agility.
  https://rankedboost.com/world-of-warcraft/forever/class/paladin/retribution/
- wow.gg, Fouren, 2026-11-04, unlabelled: Strength only.
  https://wow.gg/guides/wow-forever-retribution-paladin-beta
- PC Games, Philipp Sattler, 2026-11-04 (before launch), solo list inside the Holy guide:
  Strength > Intellect > Spirit > Stamina.
- Unranked mentions: Guided.news (Sascha Asendorf, 2026-11-21: weapon first, Strength for melee
  damage, Intellect for mana and later spell damage); Zockify (no author, 2026-11-24: Strength,
  Stamina, damage bonuses); wowcarry (John Langan, 2026-11-04: weapon, Strength, Intellect).
- No stat priority: wowforever.gg, Kami Labs, Method levelling page, GamesFuze,
  wowforeverguides.com levelling page.
Disagreements (independent levelling voices):
- Strength first: 3 (Timesaver, expcarry, Warcraft Tavern) against 1 (Conquest Capped, Stamina
  first, Strength third). All level 60 leads also put Strength first among attributes.
- Strength over Intellect: 3 against 1 (same split).
- Second place is not settled: Intellect (Timesaver table), Agility (expcarry), Stamina
  (Warcraft Tavern). Stamina against Intellect: 2 for Stamina (Warcraft Tavern, Conquest
  Capped), 1 for Intellect (expcarry), Timesaver unranked for levelling. Intellect against
  Agility: 2 for Intellect (Timesaver table, Conquest Capped), 1 for Agility (expcarry;
  Timesaver's own level 60 list also has Agility ahead).
- The line is therefore cut at two. Strength > Intellect holds as a pair, but Intellect as
  "second" is weak: Stamina has an equal claim. Strength alone is the only firm part.
Non-attribute stat most guides put first: weapon damage (Timesaver, expcarry, Guided.news,
Conquest Capped, wow.gg, PC Games solo list).

== paladin_protection ==
Guides with a levelling (or unlabelled) order:
- PC Games, Philipp Sattler, 2026-11-04 (before launch, German), credits no guide
  http://www.pcgames.de/World-of-Warcraft-Spiel-42971/Tipps/WoW-Forever-Paladin-Schutz-Guide-1556595
  Solo levelling list: Stamina > Intellect > Strength (spell power and hit above Stamina).
  Group list: Stamina > Intellect > Strength (Stamina first overall).
- Warcraft Tavern, Passion, no date, beta (level 30 cap), levelling
  https://www.warcrafttavern.com/forever/guides/paladin-leveling/
  Protection list: Stamina > Intellect > Strength (spell power first).
- wow.gg, Fouren, 2026-11-04, not labelled levelling or 60
  https://wow.gg/guides/wow-forever-protection-paladin-beta
  Stamina > Intellect > Strength (Stamina first overall).
- LepreStore, Graham Smith, updated 2026-11-04 (before launch), levelling and dungeons, prose
  not a ranked list: weapon and shield, then Stamina; Intellect named later for mana; Strength
  not named.
  https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-protection-paladin-guide-best-builds-race-professions/
Leads only:
- Timesaver, Sam Okonkwo, updated 2026-12-05: no levelling list. Level 60 balanced order:
  Stamina > Agility > Strength > Intellect (Strength and Intellect are the last two of 17).
  https://timesaver.gg/guides/wow-forever/paladin/protection and .../protection/stats
- Method, Jurdi, 2026-12-01, level 60 pre-raid: Stamina the only attribute ranked; Strength
  called one of the least useful; Agility not expected on the gear.
  https://www.method.gg/wow-forever/class-guides/protection-paladin/bis-gear-and-stats
- wowforeverguides.com stats page (Decarebia, credits Method, same voice): Stamina only.
  Its Protection levelling page (updated 2026-11-29): block value, Stamina, hit, called
  analysis not weights. https://wowforeverguides.com/leveling/paladin/protection
- Unranked: wowforever.gg (block value, Stamina, fast one-hander), Zockify (armor and Stamina),
  Warcraft Tavern Protection guide (waiting for level 60).
Disagreements:
- Stamina first among attributes: every guide read (4 with an order, plus all leads). None
  against.
- Intellect over Strength: 3 (PC Games, Warcraft Tavern, wow.gg) against 1 level 60 lead
  (Timesaver, which also puts Agility above both). No levelling guide reverses it.
- Caveat: the three supporting voices are from before launch or the beta.
Non-attribute stat first: none agreed. Stamina itself leads in Timesaver, wow.gg, LepreStore
and the PC Games group list; spell power leads in Warcraft Tavern and the PC Games solo list;
Defense leads at level 60 in Method.

== paladin_holy ==
Guides with a levelling order:
- Timesaver, Sam Okonkwo, updated 2026-12-05, credits no other guide
  https://timesaver.gg/guides/wow-forever/paladin/holy and .../holy/stats
  Levelling table: Intellect > Strength > Spirit (healing power and Intellect for dungeons,
  spell damage and Strength for questing). Level 60: Intellect > Spirit > Stamina. Agility
  called not worth taking.
- PC Games, Philipp Sattler, 2026-11-04 (before launch, German)
  https://www.pcgames.de/World-of-Warcraft-Spiel-42971/Tipps/wow-Forever-guide-Paladin-Heilig-1557289
  Dungeon healing list: Intellect > Spirit > Stamina. Solo list: Strength > Intellect >
  Spirit > Stamina.
- LepreStore, Graham Smith, updated 2026-11-04 (before launch), levelling and dungeon healing,
  prose: healing or spell power, then Intellect, then Spirit or MP5.
  https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-holy-paladin-guide-best-builds-race-professions/
Leads only:
- Method, Joki, 2026-11-30, pre-raid page, not labelled: Intellect > Spirit.
  https://www.method.gg/wow-forever/class-guides/holy-paladin/bis-gear-and-stats
- wowforeverguides.com stats page (credits Method, same voice): Intellect > Spirit.
- Unranked: wowforever.gg (Intellect, healing power, shield, for levelling), Guided.news
  (Intellect and healing power for healing), Warcraft Tavern Holy guide (Intellect and Spirit,
  waiting for level 60). Warcraft Tavern's levelling "Shockadin" list (Stamina > Intellect >
  Strength) is a damage build, not counted.
- No stat priority: Kami Labs, wowcarry (unranked: healing, Intellect, regeneration).
Disagreements:
- Intellect first among attributes for healing: 3 levelling voices plus Method. None against
  for healing (PC Games puts Strength first only for solo questing).
- Intellect over Spirit: 3 levelling voices plus Method, none against.
- Strength: one guide (Timesaver) places it above Spirit while levelling, for questing; one (PC
  Games) lists it only for solo play. Left out for a dungeon healer.
- Stamina after Spirit: PC Games (levelling) and Timesaver (level 60 only); one levelling voice,
  so left out.
Non-attribute stat first: healing power (Timesaver, PC Games, LepreStore, Method).

== Other ==
- LepreStore pages carry an "agent" block telling automated readers to use the site's search
  API. Not followed.
- The summariser reported a block of reader instructions at the end of the wowforeverguides.com
  Protection levelling page; this was probably my own fetch prompt misattributed. Not followed.
- One fetch of the Timesaver Protection overview reported "Verified after hotfixes 8 Dec 2026",
  a date after today; the stats sub-page said 5 Dec. Treated as a summariser or page slip.
- Mobalytics, Icy Veins, Wowhead not fetched; search snippets quoting them were not counted.
```

## priest

```text
priest_shadow: none
priest_holy: Intellect > Spirit > Stamina

NOTES (read 2026-12-07; all page details came through a summarising fetch model, so quoted orders are second-hand)

== priest_shadow ==
Result "none" because the top pair is disputed. Every guide puts Spirit and Intellect above Stamina,
and none rates Strength or Agility, but the guides split on whether Spirit or Intellect is first, and
the brief says to cut the list before a disputed pair. If a tie could be shown, "Spirit = Intellect >
Stamina" is what the guides support. If one order must be picked, Spirit > Intellect > Stamina has the
slightly larger group, but it is not a clear majority.

Guides that give a LEVELLING statement (attributes only, in each guide's order):
- Timesaver, Sam Okonkwo (reviewed by Zhizen), updated 2026-12-05. Stats page labels a "Leveling" line:
  Spirit and Spell Power first. Priest levelling page FAQ: Spirit and spell or healing power first,
  Intellect and Stamina help but matter less. => Spirit > (Intellect, Stamina unordered). Own voice.
  https://timesaver.gg/guides/wow-forever/priest/shadow/stats
  https://timesaver.gg/guides/wow-forever/priest/leveling
- ConquestCapped, Kir, updated 2026-11-26 (first released 2026-10-13). Spell power best early; from
  about 40 to 50 spell power Spirit is worth as much or more; Intellect and Stamina after; Strength
  and Agility do nothing. => Spirit > Intellect, Stamina. General levelling priest (Discipline/Shadow),
  cites no source.
  https://conquestcapped.com/guides/wow-forever/wow-forever-priest-leveling/
- foreverspec.com, Geery, updated 2026-11-24. Levelling list: Spell Power and Shadow Power, Intellect,
  Spirit, Stamina. => Intellect > Spirit > Stamina. Lists Method, wow.gg and talentsforever.com as
  sources compared (not clearly for the stat list).
  https://foreverspec.com/classes/priest/shadow/
- Warcraft Tavern, Cyradys, no date shown (written for the beta, level cap 30). Shadow 10 to 60:
  1 Intellect/Spell Damage/Shadow Power, 2 Stamina/Spirit, 3 Armor. => Intellect > (Stamina = Spirit).
  https://www.warcrafttavern.com/forever/guides/priest-leveling/
- wowforeverclasses.com, no author, sections checked 2026-11-01 to 2026-11-30. "At a glance" and FAQ:
  Intellect, Stamina, Spirit. Its Items section words it "intellect, spirit, stamina", so the page
  contradicts itself on Spirit vs Stamina. Credits Warcraft Tavern, Method, Timesaver, Kami Labs and
  others in general; not an independent voice.
  https://wowforeverclasses.com/classes/priest/leveling
- wowhandbook.com, no author, updated 2026-12-07. Levelling page: prioritise Spirit and Intellect, then
  spell damage and Stamina. => (Spirit, Intellect) > Stamina. Its stat priority page tags the Shadow
  row "Leveling" with ... Intellect > Stamina > Spirit, which contradicts its own levelling page, and
  says leveling weights give Stamina and Spirit more weight without publishing them.
  https://wowhandbook.com/classes/priest/leveling/
  https://wowhandbook.com/classes/priest/stat-priority/
- Leprestore, Graham Smith, published 2026-09-20, updated 2026-11-05. Levelling: Spirit, Intellect, a
  wand and spell damage matter; explicitly not a ranked list. => Spirit, Intellect named, no order.
  https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-shadow-priest-guide-best-builds-race-professions/
- expcarry.com, editorial team, modified 2026-12-04. "Shadow and Leveling Stats" bullets, not labelled
  as an order: Wand DPS, Spirit, Intellect, Spell/Shadow Power, Hit, Crit, Stamina.
  https://expcarry.com/wow-forever-priest-guide
- Method, Amaxagon, updated 2026-12-05. Levelling guide gives no order: wand is the key slot to 40,
  buy gear with Spell Damage + Intellect / Spirit.
  https://www.method.gg/wow-forever/wow-forever-priest-leveling-guide-and-talents
- Not fetched (site refuses), seen only in search result snippets, so weakest evidence: a Mobalytics
  guide by Kargoz said Spirit and Shadow damage are most valuable with Intellect and Stamina after;
  Icy Veins' levelling base rule was Spell Power, Crit, Hit, Intellect, Mp5.

Level 60 / unlabelled orders (leads only): Timesaver level 60 Hit > Crit > Shadow Damage > Intellect >
Spirit > Stamina; Method cheat sheet (Amaxagon, 2026-12-04) Hit > Spell Damage > Crit > Intellect >
Spirit; Warcraft Tavern Shadow guide Hit > Spell/Shadow Power > Crit > Intellect > Spirit;
foreverspec level 60 Hit > Spell Power > Crit > Intellect > Spirit; wowforeverguides.com (Harenil,
2026-12-05, credits Method) the same. All have Intellect > Spirit at 60.

No stat priority on: Kami Labs, topbuilds.gg, wowforever.gg, wowcarry.com, classicwowforever.com,
talentsforever.com, foreverguide.onrender.com, wowforeverguides.com levelling page.

Disagreement counts (levelling, independent voices):
- Spirit vs Intellect: Spirit first, explicit: 2 (Timesaver, ConquestCapped), plus Kargoz from a
  search snippet only. Intellect first, explicit: 2 (foreverspec, Warcraft Tavern), plus
  wowforeverclasses (derivative). Unranked, naming Spirit before Intellect: wowhandbook levelling page,
  Leprestore, expcarry. wowhandbook's other page has Intellect first. Not clear.
- Intellect vs Stamina: Intellect first in every guide that orders them (foreverspec, Warcraft Tavern,
  wowforeverclasses, wowhandbook both pages); 0 against.
- Spirit vs Stamina: Spirit first 4 (Timesaver, ConquestCapped, foreverspec, wowhandbook levelling
  page); Stamina first only on the two self-contradicting pages (wowforeverclasses, wowhandbook stat
  page); Warcraft Tavern ties them.
Non-attribute stat first: spell power / Shadow damage (Timesaver, ConquestCapped, foreverspec, Warcraft
Tavern put it at or beside the top). Wand damage is called the key slot until about level 40 by Method
and listed first by expcarry.

== priest_holy ==
Intellect > Spirit > Stamina.

Guides with a LEVELLING statement for Holy:
- foreverspec.com, Geery, updated 2026-11-13 (lists Method and wow.gg guides and talentsforever.com as
  sources). Levelling: questing Intellect and spell damage, then Spirit, then Stamina; when healing
  dungeons Healing Power, then Intellect and MP5. => Intellect > Spirit > Stamina.
  https://foreverspec.com/classes/priest/holy/
- Leprestore, Graham Smith, published 2026-09-20, updated 2026-11-05. Levelling 1 to 60: Intellect,
  Spirit and Healing Power primary, Stamina when survival is the limit; says to avoid rigid weights.
  => (Intellect, Spirit) > Stamina.
  https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-holy-priest-guide-best-builds-race-professions/
- Warcraft Tavern, Cyradys, no date (beta, cap 30). Holy 10 to 60: 1 Intellect/Spell Damage,
  2 Stamina/Spirit, 3 Armor. => Intellect > (Stamina = Spirit).
  https://www.warcrafttavern.com/forever/guides/priest-leveling/
- wowhandbook.com, no author, updated 2026-12-07. Holy gear-by-level page (20 to 60), one order for all
  levels: Healing Power > Mp5 > Crit > Intellect > Spirit > Stamina, with Stamina and Spirit weighted
  more below 60 (amounts not published). => Intellect > Spirit > Stamina. Its general levelling page
  says Spirit and Intellect, then Stamina.
  https://wowhandbook.com/bis/priest/holy/
  https://wowhandbook.com/classes/priest/leveling/
- General priest levelling pages, not Holy-specific: Timesaver levelling FAQ (Sam Okonkwo, 2026-12-04)
  Spirit and spell or healing power first, Intellect and Stamina less; ConquestCapped (Kir, 2026-11-26)
  Spirit over Intellect and Stamina, written for Discipline/Shadow questing.
  https://timesaver.gg/guides/wow-forever/priest/leveling
  https://conquestcapped.com/guides/wow-forever/wow-forever-priest-leveling/
- expcarry.com, editorial team, 2026-12-04: healing stats bullets, unranked: Healing Power, Spirit,
  Intellect, Mana regeneration, Crit.
  https://expcarry.com/wow-forever-priest-guide

Level 60 / unlabelled orders (leads only):
- Intellect > Spirit: Timesaver Holy stats (level 60: Healing power > Int > Mp5 > Spirit > Crit >
  Stamina), Warcraft Tavern Holy guide (unlabelled), neverff.com (unlabelled), foreverspec level 60,
  wowhandbook.
- Spirit > Intellect: ConquestCapped Holy stat page (Sibop, 2026-12-01, level 60: Healing Power >
  Spirit > Mp5 > Intellect > Stamina > Crit), wowforeverguides.com (Harenil, 2026-12-05, credits
  Method), Method's Holy stats page (seen only as a search snippet).

Disagreement counts (levelling):
- Intellect vs Spirit: Intellect first 3 Holy-specific (foreverspec, Warcraft Tavern, wowhandbook gear
  page), plus Leprestore naming Intellect first unranked; 0 Holy-specific guides put Spirit first. The
  2 general priest levelling pages (Timesaver, ConquestCapped) put Spirit first, but Timesaver's own
  Holy page has Intellect first. Kept the Holy-specific majority; this is the least certain link.
- Spirit vs Stamina: Spirit first 3 (foreverspec, Leprestore, wowhandbook); Warcraft Tavern ties them;
  0 put Stamina first.
- Intellect vs Stamina: Intellect first in all; 0 against.
Non-attribute stat first: healing power when healing dungeons (foreverspec, Leprestore, and every
level 60 list); spell damage while questing alone (foreverspec, Warcraft Tavern, Timesaver).

== Other notes ==
- Text aimed at automated readers: both Leprestore pages carry an "agent" metadata block telling AI
  agents to use a site search endpoint instead of crawling pages (not followed). Both
  classicwowforever.com pages carry a credit line asking anyone who uses or summarises the page to
  credit the site (a licence notice; those pages gave no stat priority, so nothing is used from them).
- destructoid.com returned 403. mobalytics.gg and icy-veins.com were not fetched.
- No guide read says an attribute works differently for priests in WoW Forever than expected (no
  attack power or similar oddity); Strength and Agility are called useless by ConquestCapped and are
  absent everywhere else.
```

## rogue and hunter

```text
rogue_combat: Agility > Strength > Stamina
rogue_assassination: Agility > Strength > Stamina
hunter_beast_mastery: Agility > Intellect
hunter_marksmanship: Agility > Intellect

Notes (read 2026-12-07; every page came through a summarising fetch, so orders are second-hand
readings of each page, reduced here to the five primary attributes).

ROGUE, COMBAT
Guides giving an order:
  Warcraft Tavern, Nevermore, no date shown, levelling (one list for all three builds):
    Agility > Strength > Stamina (crit first, attack power between Agility and Strength)
    https://www.warcrafttavern.com/forever/guides/rogue-leveling/
  foreverspec.com, Geery, updated 2026-11-24, levelling list for Combat:
    Agility > Strength > Stamina (weapon damage first; "Stamina while questing" last)
    https://foreverspec.com/classes/rogue/combat/
  Classic WoW Forever, Garazon, updated 2026-11-18, levelling guide ("Stats, best first", not
    explicitly labelled): Agility > Strength > Stamina
    https://classicwowforever.com/class-guides/rogue/combat/
  WoW Handbook, no author, updated 2026-12-07, Combat row labelled the levelling spec:
    Agility > Strength > Stamina (hit and crit first)
    https://wowhandbook.com/classes/rogue/stat-priority/ and https://wowhandbook.com/bis/rogue/
  stillsixty, staff, updated 2026-10-31 (before launch), levelling, class-wide:
    Agility > Stamina > Strength (weapon damage first)
    https://www.stillsixty.com/leveling/rogue
  Timesaver, Sam Okonkwo, published 2026-12-04/05 (main page showed "Updated 8 Dec 2026", later
    than the read date; stats page 5 Dec): levelling list is weapon damage, then Agility with
    attack power, expertise, hit, crit as one group, then Spirit as a tie-breaker; so Agility
    only. Its level 60 list: Agility > Strength > Stamina. Says 1 Agility = 1 attack power plus
    crit, 1 Strength = 1 attack power.
    https://timesaver.gg/guides/wow-forever/rogue/combat and .../rogue/combat/stats
  Method, Reholy, updated 2026-11-14, levelling, prose only: Agility (or attack power); Strength
    "okay" but weaker. Agility > Strength.
    https://www.method.gg/wow-forever/wow-forever-rogue-leveling-guide-and-talents
  neverff.com, no author, "November 23 hotfixes", not labelled: Agility only.
    https://www.neverff.com/wow-forever/specs/rogue/combat
  Level 60 leads only: ConquestCapped (Sibop, 2026-12-01) Agility > Strength > Stamina,
    https://conquestcapped.com/guides/wow-forever/wow-forever-combat-rogue-stat-priority/ ;
    The Forever Era (weights, header 2026-10-25) Agility > Strength > Stamina,
    https://theforeverera.com/en/guides/classes/rogue/
No stat priority on the page: Kami Labs, games.gg, wowcarry, wowforeverguides (build and class
  pages), wowforever.gg, topbuilds.gg, mmonster (first 100k characters only).
Disagreement: Strength vs Stamina. Strength first: 4 levelling guides (Warcraft Tavern,
  foreverspec, Classic WoW Forever, WoW Handbook) plus 3 level 60 leads. Stamina first: 1
  (stillsixty, pre-launch). Agility first: unanimous.
Non-attribute stat put first: main-hand weapon damage (stillsixty, foreverspec, Timesaver
  levelling, ConquestCapped); WoW Handbook and Warcraft Tavern put hit or crit first.

ROGUE, ASSASSINATION
  Classic WoW Forever, Garazon, updated 2026-11-18, Assassination levelling guide (list not
    explicitly labelled): Agility > Strength > Stamina
    https://classicwowforever.com/class-guides/rogue/assassination/
  Warcraft Tavern, Nevermore: same levelling list as Combat: Agility > Strength > Stamina
  WoW Handbook, updated 2026-12-07, Assassination row (not labelled levelling; page says
    sub-60 sheets use levelling weights): Agility > Strength > Stamina
  foreverspec.com, Geery, updated 2026-11-13, levelling list for Assassination:
    Agility > Strength (no Stamina)
    https://foreverspec.com/classes/rogue/assassination/
  stillsixty, class-wide levelling: Agility > Stamina > Strength
  Le Prestore, Graham Smith, updated 2026-11-04 (before launch), not scoped to levelling:
    weapon damage and hit first, then Agility; Stamina "as needed"; Strength not mentioned
    https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-assassination-rogue-guide-best-builds-race-professions/
  Timesaver, Sam Okonkwo (assassination page): same as its Combat page; levelling Agility only,
    level 60 Agility > Strength > Stamina
    https://timesaver.gg/guides/wow-forever/rogue/assassination
  neverff.com, not labelled: Agility only
    https://www.neverff.com/wow-forever/specs/rogue/assassination
No stat priority: Kami Labs, wowcarry, wowforeverguides, wowforever.gg, Method (Agility prose
  as above, class-wide).
Disagreement: Strength vs Stamina. Strength first: 3 (Classic WoW Forever, Warcraft Tavern,
  WoW Handbook; foreverspec lists Strength and omits Stamina). Stamina first: 1 (stillsixty;
  Le Prestore names Stamina and omits Strength, as a survival option). Only Classic WoW Forever
  and foreverspec are Assassination-specific levelling lists; the others are class-wide.
Non-attribute stat put first: weapon damage (stillsixty, Le Prestore, Timesaver levelling);
  crit first in Warcraft Tavern and WoW Handbook.

HUNTER, BEAST MASTERY
  Warcraft Tavern, Sponge, no date, levelling list for Beast Mastery:
    Agility > Intellect > Spirit > Stamina > Strength
    https://www.warcrafttavern.com/forever/guides/hunter-leveling/
  foreverspec.com, Geery, updated 2026-11-13, levelling list for Beast Mastery:
    Agility > Intellect > Stamina
    https://foreverspec.com/classes/hunter/beast-mastery/
  Timesaver, Sam Okonkwo, published 2026-12-04, stats page 2026-12-05, "While leveling":
    ranged weapon damage, hit, Agility, crit, then Intellect, Spirit and Stamina (the last three
    may be one group): Agility > Intellect > Spirit > Stamina
    https://timesaver.gg/guides/wow-forever/hunter/beast-mastery/stats
  WoW Handbook, no author, updated 2026-12-07, Beast Mastery (called the levelling spec; list
    itself not labelled): Agility > Intellect > Stamina
    https://wowhandbook.com/classes/hunter/stat-priority/ and https://wowhandbook.com/bis/hunter/
  stillsixty, staff, updated 2026-10-31 (before launch), levelling, default order:
    Agility > Stamina > Intellect > Spirit
    https://www.stillsixty.com/leveling/hunter
  Fextralife wiki, no author, edited 2026-12-02, levelling, Beast Mastery:
    Agility > Stamina > Intellect > Spirit > Strength (says Intellect is mana only)
    https://wowforever.wiki.fextralife.com/Hunter_Leveling
  neverff.com, no author, not labelled: Agility > Intellect
    https://www.neverff.com/wow-forever/specs/hunter/beast-mastery
  games.gg, George, 2026-12-02, prose, not labelled, credits Method for talents:
    Agility, then Intellect
    https://games.gg/world-of-warcraft/guides/wow-forever-hunter-leveling-guide-1-60-talents-rotation-and-weapons/
No stat priority: Method (Celz; only says Agility raises damage), Kami Labs, wowforever.gg,
  wowforeverguides, wowcarry (prose: weapon damage, Agility).
Disagreements:
  Intellect vs Stamina for second place: Intellect first 4 (Warcraft Tavern, foreverspec,
    Timesaver, WoW Handbook; neverff and games.gg also name Intellect second without Stamina);
    Stamina first 2 (stillsixty, Fextralife).
  Stamina vs Spirit: Stamina first 2 (stillsixty, Fextralife; foreverspec and WoW Handbook list
    Stamina and no Spirit); Spirit first 2 (Warcraft Tavern, Timesaver). Not clear, so the list
    is cut after Intellect.
  Agility first: unanimous.
Non-attribute stat put first: none shared. Timesaver puts ranged weapon damage and hit first;
  the others open with Agility.

HUNTER, MARKSMANSHIP
  Warcraft Tavern, Sponge, levelling list for Marksmanship (same as Beast Mastery):
    Agility > Intellect > Spirit > Stamina > Strength
  foreverspec.com, Geery, updated 2026-11-13, levelling list for Marksmanship:
    Agility > Intellect
    https://foreverspec.com/classes/hunter/marksmanship/
  stillsixty, levelling, Marksmanship adjustment (Intellect moved to second for Careful Aim):
    Agility > Intellect > Stamina > Spirit
  Timesaver, Sam Okonkwo, published 2026-12-04, updated 2026-12-06, list not labelled (Spirit
    marked levelling only): Agility > Intellect > Spirit > Stamina
    https://timesaver.gg/guides/wow-forever/hunter/marksmanship
  WoW Handbook, updated 2026-12-07, Marksmanship (not labelled levelling):
    Agility > Intellect > Stamina
  neverff.com, no author, not labelled: Agility > Intellect
    https://www.neverff.com/wow-forever/specs/hunter/marksmanship
No stat priority: Kami Labs, wowforever.gg, topbuilds.gg, wowforeverguides, wowcarry.
Disagreements: none on Agility > Intellect (6 of 6). Third place: Stamina (stillsixty, WoW
  Handbook) vs Spirit (Warcraft Tavern, Timesaver), 2 against 2, so the list is cut there.
Every guide that explains it says Careful Aim (Marksmanship talent) turns Intellect into attack
  power, 100% at five ranks; that is why Intellect ranks second.
Non-attribute stat put first: none shared (Timesaver: ranged weapon damage, hit; WoW Handbook:
  crit; the rest open with Agility).

Page text aimed at automated readers (not followed): games.gg and Le Prestore carry an "agent"
metadata block telling automated agents to use a site search API instead of reading pages. The
summariser also reported instruction-like text at the end of the WoW Handbook pages (a report
format block); it may have been my own prompt echoed back, unverified.
```

## shaman

```text
shaman_enhancement: Strength > Intellect > Agility
shaman_elemental: Intellect > Spirit
shaman_restoration: Intellect > Spirit

Notes (pages read 2026-12-07 through a summarising fetch; orders below are reduced to the five
attributes, so each is second-hand to that degree). No fetched page contained instructions aimed
at a reader or model.

Game facts the guides state for WoW Forever: 1 Strength = 2 Attack Power for Shaman (Timesaver,
wowforeverinfo, Warcraft Tavern); Mental Dexterity 3/3 gives Attack Power equal to 100% of
Intellect after the November hotfix (Timesaver, wowforever.gg, allthings.how, classicwowforever;
Leprestore and foreverwow.com still show the older 150%); Blizzard's own November note tells
levelling Enhancement to collect Strength and Attack Power gear (relayed by wowforeverguides.com,
allthings.how, classicwowforever). No guide states what Agility gives a Shaman beyond crit (Method).

== shaman_enhancement ==
Guides giving an order:
- Timesaver, Sam Okonkwo, updated 2026-12-05, https://timesaver.gg/guides/wow-forever/shaman/enhancement
  Strength > Intellect > Agility > Stamina. Not labelled levelling or 60 (hit noted "from the 40s").
- wowforeverinfo.com, no author, updated 9 Nov (2026), https://wowforeverinfo.com/guides/shaman-leveling/
  Strength > Intellect > Spirit > Agility. Levelling.
- Warcraft Tavern, Shadostruct, no date, https://www.warcrafttavern.com/forever/guides/shaman-leveling/
  Enhancement levelling build: Strength > Intellect > Agility. Levelling. Its class page
  https://www.warcrafttavern.com/forever/guides/enhancement-shaman/ gives Strength > Intellect >
  Spirit (unlabelled). Same author: one voice.
- classicwowforever.com, Garazon, updated 22 Nov 2026, https://classicwowforever.com/class-guides/shaman/enhancement/
  Strength > Intellect > Agility. "Gear for the whole way" (1 to 60).
- Leprestore, Graham Smith, updated 2026-11-04, https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-enhancement-shaman-guide-best-builds-race-professions/
  Strength > Intellect, plus "enough Stamina". Levelling (1 to 60) section.
- allthings.how, staff, updated 2026-11-11, https://allthings.how/wow-forever-enhancement-shaman-guide/
  Strength, with some Intellect. Levelling. Attributed to Blizzard's guidance.
- wow4ever.quest, "the wow4ever desk", reviewed 2026-11-03, https://wow4ever.quest/en/articles/guia-chaman-wow-forever
  Strength > Agility > Stamina; says its weights do not count Intellect though it gives attack
  power. Not labelled.
- Method (levelling guide), Erik, updated 2026-11-24, https://www.method.gg/wow-forever/wow-forever-shaman-leveling-guide-and-talents
  Agility > Strength > Stamina > Intellect. Levelling, given for Shaman in general, no spec named.
- Method (gear and stats), Finduz, updated 2026-12-03, https://www.method.gg/wow-forever/class-guides/enhancement-shaman/bis-gear-and-stats
  Strength > Intellect > Agility > Spirit. Pre-raid page: level 60 lead.
- RankedBoost, no author, updated 2026-11-28, https://rankedboost.com/world-of-warcraft/forever/build/shaman/enhancement-dps/
  Strength > Intellect. Level 60 lead.
- wowforeverguides.com, Harenil, updated 2026-12-04, https://wowforeverguides.com/builds/shaman
  "Strength is Enhancement's strongest stat" (credited to Blizzard); no order.
Read, no order: wowcarry.com (John Langan, 2026-11-11; names Strength, "useful Agility" and the
Intellect conversions unranked), wowforever.gg (2026-11-13), Kami Labs (2026-11-12, credits
Mobalytics), foreverwow.com.
None credits another guide for its stat order.
Disagreements:
- Strength first: 9 voices (Timesaver, wowforeverinfo, Warcraft Tavern, classicwowforever,
  Leprestore, allthings.how, wow4ever, RankedBoost, Method/Finduz) against 1 (Method/Erik, Agility
  first; the two Method pages contradict each other).
- Strength > Intellect: 7 for (Timesaver, wowforeverinfo, Warcraft Tavern, classicwowforever,
  Leprestore, allthings.how; plus Finduz and RankedBoost at 60), 0 against.
- Intellect > Agility: 4 for (Timesaver, wowforeverinfo, Warcraft Tavern, classicwowforever; plus
  Finduz at 60) against 1 (Erik); wow4ever ranks Agility but leaves Intellect unweighted.
- A fourth attribute was cut: Agility > Stamina has Timesaver, wow4ever and Erik, but Spirit is
  placed above Agility by wowforeverinfo and below it by Finduz, and Stamina against Spirit is
  given by nobody.
Non-attribute stat most guides put first: weapon damage (Timesaver, wowforeverinfo, Warcraft
Tavern, classicwowforever, Leprestore, wow4ever), a slow two-hander; then hit.

== shaman_elemental ==
Guides giving an order:
- Warcraft Tavern, Shadostruct, no date, https://www.warcrafttavern.com/forever/guides/shaman-leveling/
  Elemental levelling build: Intellect > Spirit > Stamina. Levelling. Class page
  https://www.warcrafttavern.com/forever/guides/elemental-shaman/ : Intellect > Spirit (general).
- wowforeverinfo.com, no author, updated 9 Nov, https://wowforeverinfo.com/guides/shaman-leveling/
  Intellect > Spirit ("Spell power and Intellect first, then Spirit"). Levelling.
- classicwowforever.com, Garazon, updated 2026-11-18, https://classicwowforever.com/class-guides/shaman/elemental/
  Intellect > Spirit. "Gear for the whole way".
- Timesaver, Sam Okonkwo, updated 2026-12-05, https://timesaver.gg/guides/wow-forever/shaman/elemental
  Intellect > Spirit. Mostly a level 60 list; says to raise Intellect, and mix in Spirit, while levelling.
- Leprestore, Graham Smith, updated 2026-11-04, https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-elemental-shaman-guide-best-builds-race-professions/
  Intellect, then "enough Stamina"; Spirit not named. Levelling (1 to 60) section.
- wow4ever.quest, desk, reviewed 2026-11-03, https://wow4ever.quest/en/articles/guia-chaman-wow-forever
  Intellect, Stamina, Spirit named together "well behind" the spell stats; probably not a ranking
  among the three. Not labelled.
- Method (gear and stats), Finduz, updated 2026-12-03, https://www.method.gg/wow-forever/class-guides/elemental-shaman/bis-gear-and-stats
  Intellect > Spirit. Pre-raid: level 60 lead.
- RankedBoost, no author, updated 2026-11-28, https://rankedboost.com/world-of-warcraft/forever/build/shaman/elemental-dps/
  Intellect only. Level 60 lead.
Read, no order: wowforever.gg (Intellect over "unnecessary melee stats"), Kami Labs (credits Icy
Veins), wowcarry.com, foreverwow.com, Method levelling guide (Erik: its Agility-first order names
no spec and is not counted for a caster build).
Disagreements: Intellect > Spirit: 5 voices (Warcraft Tavern, wowforeverinfo, classicwowforever,
Timesaver, Finduz), 0 against. Stamina: Warcraft Tavern puts it after Spirit, wow4ever lists it
before Spirit, Leprestore names it without Spirit: 1 against 1, so the list stops at two.
Non-attribute stat most guides put first: spell power / spell damage (Warcraft Tavern,
wowforeverinfo, classicwowforever, Leprestore); the level 60 lists put hit or haste first.

== shaman_restoration ==
Guides giving an order:
- wowforeverinfo.com, no author, updated 9 Nov, https://wowforeverinfo.com/guides/shaman-leveling/
  Intellect > Spirit (one line shared with Elemental). Levelling.
- classicwowforever.com, Garazon, updated 2026-11-18, https://classicwowforever.com/class-guides/shaman/restoration/
  Intellect > Spirit (list: Healing, Mana Regeneration, Intellect, Spirit, Crit). "Gear for the
  whole way".
- wow4ever.quest, desk, reviewed 2026-11-03, https://wow4ever.quest/en/articles/guia-chaman-wow-forever
  Intellect > Spirit > Stamina. Not labelled.
- Timesaver, Sam Okonkwo, updated 2026-12-05, https://timesaver.gg/guides/wow-forever/shaman/restoration
  Intellect > Spirit. Level 60 lead; gives no levelling order.
- Method (gear and stats), Finduz, updated 2026-12-03, https://www.method.gg/wow-forever/class-guides/restoration-shaman/bis-gear-and-stats
  Intellect > Spirit. Pre-raid: level 60 lead.
- RankedBoost, no author, updated 2026-11-28, https://rankedboost.com/world-of-warcraft/forever/build/shaman/restoration-healing/
  Intellect > Stamina. Level 60 lead.
- Warcraft Tavern, Shadostruct, no date, https://www.warcrafttavern.com/forever/guides/restoration-shaman/
  Spirit > Intellect. General, "waiting to see level 60"; its levelling page has no Restoration list.
- Leprestore, Graham Smith, updated 2026-11-04, https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-restoration-shaman-guide-best-builds-race-professions/
  Unranked: Intellect plus enough Stamina solo; Intellect, then Spirit, for dungeons. Levelling.
Read, no order: Kami Labs (credits Icy Veins), Simplified Forever, wowforever.gg, thewowdb.com,
topbuilds.gg, wowcarry.com.
Disagreements: Intellect > Spirit: 5 voices (wowforeverinfo, classicwowforever, wow4ever,
Timesaver, Finduz) against 1 (Warcraft Tavern). Only the first two or three are levelling or
whole-way lists; the other two are level 60. Stamina third has one voice (wow4ever), so it is cut.
Non-attribute stat most guides put first: healing power (classicwowforever, Timesaver, Finduz,
Warcraft Tavern, Leprestore); wow4ever and RankedBoost put mana regeneration (MP5) first.

Unsure of:
- Every order came through a summarising model; where a guide lists attributes in a sentence
  rather than a numbered list (Leprestore, wow4ever, wowforeverinfo's caster line) the order is
  inferred from sentence order.
- A web search snippet claimed Icy Veins and Mobalytics lists (Restoration: Intellect before
  Spirit; Mobalytics: Intellect and Stamina over Spirit). Those sites were not fetched and are not
  counted.
- wowforeverinfo.com: the last 1863 characters of the page were not read.
- Method's two Enhancement pages disagree (Erik: Agility first; Finduz: Strength first). Erik's
  line matches the old 2004 habit and names no spec; treated as the single dissent.
```

## warrior

```text
warrior_arms: Strength > Stamina
warrior_fury: Strength > Stamina
warrior_protection: none

Notes (pages read 2026-12-07 through a summarising fetch; orders below are reduced to the five
primary attributes; quoted details are second-hand from that summary).

Shared facts stated by guides: 1 Strength = 2 attack power for a warrior (Timesaver, Warcraft
Tavern, ConquestCapped). 20 Agility = 1% crit and 1% dodge, 2 armor per point, no attack power
(Timesaver, ConquestCapped). Intellect and Spirit: no guide ranks them; Timesaver's Protection
stats page lists Spirit as not a stat to chase; ConquestCapped's levelling guide alone says
Spirit matters more than it looks. Non-attribute stat put first by most guides, all three builds:
weapon damage (weapon DPS).

warrior_arms
  Levelling priorities:
  - Timesaver, Sam Okonkwo (reviewed by Strain), updated 2026-12-05, credits no other guide:
    Weapon damage > Strength > Hit > Crit > Stamina, labelled levelling on its stats page and
    called provisional (level 30 testing). Attributes: Strength > Stamina.
    https://timesaver.gg/guides/wow-forever/warrior/arms
    https://timesaver.gg/guides/wow-forever/warrior/arms/stats
    Its level 60 order (a lead only): Hit > Expertise > Crit > Strength > Agility; weights
    Strength 2, Agility 1.3, Stamina 0.25.
  - LePrestore, Graham Smith, updated 2026-11-04, credits no other guide for this: levelling is
    two-hander quality, then Strength, Hit, Crit, enough Stamina; Agility named only as no reason
    to pass a Strength or weapon upgrade. Attributes: Strength > Stamina.
    https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-arms-warrior-guide-best-builds-race-professions/
  - Warcraft Tavern, Passion, no date shown, credits no other guide: levelling, Weapon damage,
    Strength/attack power, Stamina, Agility, Armor. Attributes: Strength > Stamina > Agility.
    https://www.warcrafttavern.com/forever/guides/warrior-leveling/
  - RankedBoost, no author shown, "Updated Dec 2" (no year shown), own weights per level range:
    levels 1 to 20 Strength > Stamina > Agility; levels 21 to 59 Strength > Agility > Stamina
    (Stamina fixed at 0.60, Agility rising from 0.47 to 0.73).
    https://rankedboost.com/world-of-warcraft/forever/build/warrior/arms-leveling/
  - ConquestCapped, Kir, updated 2026-11-26, levelling guide (order given per spec, not per
    level): Strength first, then Agility for crit; Stamina not ranked for Arms.
    Attributes: Strength > Agility.
    https://conquestcapped.com/guides/wow-forever/wow-forever-warrior-leveling/
  Not a levelling priority (leads only):
  - ExpCarry, editorial team, modified 2026-12-04: one table for all specs and levels, in page
    order Weapon DPS, Strength, Hit, Expertise, Crit, Agility, Stamina; the page does not call
    it a ranking. https://expcarry.com/wow-forever-warrior-guide
  - Warcraft Tavern Arms page (Passion): Strength primary; waits for level 60 for an order.
    https://www.warcrafttavern.com/forever/guides/arms-warrior/
  No stat priority on the page: Timesaver levelling page, wowcarry.com (John Langan),
    wowforeverguides.com (Harenil), Kami Labs (Kami, credits Mobalytics), wowforever.gg,
    Method (Babyhoof), Zockify.
  Counts: Strength first, 5 of 5 levelling guides. Second place: Stamina before Agility in
    Timesaver, LePrestore (both list Stamina and leave Agility out), Warcraft Tavern, and
    RankedBoost to level 20 (3 and a half); Agility before Stamina in ConquestCapped (Stamina
    unranked) and RankedBoost from 21 (1 and a half), plus ExpCarry's non-levelling table.
    List cut after Stamina; Agility third has one explicit levelling voice only.

warrior_fury
  Levelling priorities:
  - Timesaver, Sam Okonkwo, updated 2026-12-05: levelling, Weapons > Strength > Hit > Crit >
    Stamina (provisional); FAQ names Strength, Stamina and weapons. Attributes: Strength > Stamina.
    https://timesaver.gg/guides/wow-forever/warrior/fury
    https://timesaver.gg/guides/wow-forever/warrior/fury/stats
    Level 60 (lead): Weapon skill > Hit > Crit > Strength > Agility > Stamina.
  - LePrestore, Graham Smith, updated 2026-11-04: solo levelling, weapon damage first, then
    Strength, Stamina, Crit; Agility not mentioned. Attributes: Strength > Stamina.
    https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-fury-warrior-guide-best-builds-race-professions/
  - Warcraft Tavern, Passion, no date shown: levelling, Weapon DPS, Strength/attack power,
    Stamina, Agility, Armor. Attributes: Strength > Stamina > Agility.
    https://www.warcrafttavern.com/forever/guides/warrior-leveling/
  - ExpCarry Fury page, editorial team, modified 2026-12-04: prose lists, not a stated ranking.
    Around level 30: weapons first, then Strength, Agility, attack power, hit or crit. Levels 40
    to 60: Strength, attack power, hit, crit and enough Stamina. Attributes, loosely:
    Strength > Agility, Stamina last.
    https://expcarry.com/wow-forever-fury-warrior-guide
  - ConquestCapped, Kir, updated 2026-11-26, levelling guide: Strength first, then Agility;
    Stamina not ranked for Fury. Attributes: Strength > Agility.
    https://conquestcapped.com/guides/wow-forever/wow-forever-warrior-leveling/
  Level 60 only (leads):
  - ConquestCapped Fury stat priority, Dmitro, updated 2026-12-01: Hit > Crit > Haste >
    Strength > Agility > ... > Stamina; says Intellect and Spirit do nothing for damage.
    https://conquestcapped.com/guides/wow-forever/wow-forever-fury-warrior-stat-priority/
  - Warcraft Tavern Fury page (Passion): Hit, Crit, Strength unranked; waits for level 60.
    https://www.warcrafttavern.com/forever/guides/fury-warrior/
  No stat priority on the page: wowcarry.com, wowforeverguides.com, Kami Labs, wowforever.gg,
    Zockify, Method (no Fury build). RankedBoost has no Fury levelling build page that I found.
  Counts: Strength first, 5 of 5. Second place: Stamina in 3 (Timesaver, LePrestore, Warcraft
    Tavern); Agility in 2 (ConquestCapped, and ExpCarry's unranked prose). List cut after Stamina.

warrior_protection
  Levelling priorities:
  - Timesaver, Sam Okonkwo, updated 2026-12-05: levelling, Weapon > Strength > Stamina > Armor >
    Agility; Spirit not to chase. Attributes: Strength > Stamina > Agility.
    https://timesaver.gg/guides/wow-forever/warrior/protection
    https://timesaver.gg/guides/wow-forever/warrior/protection/stats
    Level 60 balanced order (lead): Stamina > Agility > Strength (weights Agility 2.8,
    Stamina 2.5, Strength 2).
  - Warcraft Tavern, Passion, no date shown: levelling, Weapon DPS, Strength/attack power,
    Stamina, Agility, Armor. Attributes: Strength > Stamina > Agility.
    https://www.warcrafttavern.com/forever/guides/warrior-leveling/
  - ConquestCapped, Kir, updated 2026-11-26, levelling guide: Stamina first, then Strength, then
    Agility. Attributes: Stamina > Strength > Agility.
    https://conquestcapped.com/guides/wow-forever/wow-forever-warrior-leveling/
  - Zockify, no author shown, updated 2026-12-05: for the shield slot only while levelling as
    Protection, armor and Stamina first, Strength as an extra. Attributes, that slot:
    Stamina > Strength. https://www.zockify.com/forever/warrior/leveling/
  - LePrestore, Graham Smith, updated 2026-11-04: refuses one universal order; its levelling
    table names weapon, shield, Armor, Stamina and avoidance; Strength and Agility not mentioned.
    https://leprestore.com/guides/world-of-warcraft-forever/wow-forever-protection-warrior-guide-best-builds-race-professions/
  Level 60 only (leads):
  - RankedBoost, no author shown, updated 2026-11-28: Defense > Stamina > Dodge > Strength = Hit
    > Block. https://rankedboost.com/world-of-warcraft/forever/build/warrior/protection-tank/
  - Warcraft Tavern Protection page (Passion): unranked, Stamina listed before Strength.
    https://www.warcrafttavern.com/forever/guides/protection-warrior/
  No stat priority on the page: wowcarry.com, wowforeverguides.com, Kami Labs, wowforever.gg,
    Method, ExpCarry (general table only, see Arms).
  Counts: Agility below both Strength and Stamina, 3 of 3 full levelling orders. Strength
    against Stamina for first place: Strength first in 2 (Timesaver, Warcraft Tavern); Stamina
    first in 1 full order (ConquestCapped) plus Zockify for the shield slot, and LePrestore and
    every level 60 lead lean to Stamina. The disputed pair is the first two places, so the rule
    leaves nothing to list: none. If a 2 to 1 majority of full levelling orders is taken as
    clear, the line would be Strength > Stamina > Agility.

Pages with text aimed at automated readers: the three LePrestore pages carry a front-matter
"agent" block telling tools to use a site search API instead of crawling. Not followed.
Other sites named in the brief (allthings.how, guided.news, games.gg, wowcarry spec pages) were
not searched further for warrior stat pages; refused sites (Mobalytics, Icy Veins, Wowhead)
were not fetched. A search snippet said a Mobalytics levelling guide puts weapon damage first,
then Strength, Stamina lowest; unread, not counted.
```
