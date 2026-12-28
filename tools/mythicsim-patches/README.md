# Local changes to the MythicSim Forever engine

`justac.patch` holds what `tools/forever_sim_bench.py` needs from this engine and it does not have. MythicSim is the
bench's main simulator since 2026-12-28; the Go simulator ([forever-sim-patches](../forever-sim-patches/README.md))
still supplies the items, the character sheet and the options MythicSim lacks.

- Engine: https://github.com/sage3648/mythicsim-forever-engine (MIT License, Copyright (c) 2026 MythicSim
  contributors, Copyright (c) 2022 wowsims team; the licence text is the engine's `LICENSE`, also kept at
  [forever-apl-src/LICENSE](../forever-apl-src/LICENSE)). The patch is a derived work of that code and stays under its MIT
  License.
- Base revision: `02a5dd8769c598a4eaf25e921e2c8ca59fedec1a`. Maintained daily as of 2026-12-28, mostly by one person.

Apply and build (from the engine's checkout; the Rust version is in its `rust-toolchain.toml`):

    git apply <JustAC>/tools/mythicsim-patches/justac.patch
    cargo build --release --bin forever-engine

The bench looks for `target/release/forever-engine` in the checkout.

## What it changes

Everything is off unless the request or the environment asks for it, except the last three rows.

| Change | Why |
|---|---|
| Fights that end when the target's health runs out | Levelling fights are short; the engine only had fights of a fixed length |
| The pull model (`WOWSIM_PULL_MODEL`, `WOWSIM_PULL_CLOCK`, as in the Go simulator) | The target walks up to a ranged puller instead of standing on them |
| A wand auto attack for priest, mage and warlock (`player.wandAutoAttack`), which waits half a second into the fight | The engine had no wand. A free shot at time zero added 4 to 31% in short fights |
| Arrows bought from vendors | A levelling hunter shoots them |
| Hits push casts back as measured in game (`WOWSIM_MEASURED_PUSHBACK=1`): 1.0, 0.8, 0.6, 0.4 seconds, never more than the cast has run | No class spell carried the engine's pushback flag, so casters were never slowed. The measurement is in [FOREVER_COMBAT_SIGNALS.md](../../Documentation/FOREVER_COMBAT_SIGNALS.md); a fifth hit (0.2) is assumed |
| Effects on the target's swings are left out instead of refusing the fight (`WOWSIM_LEAVE_OUT_TANK_EFFECTS=1`); each is named in the bench report | A solo player is the target's "tank", and the engine refuses such fights when a stun, a slow or a reflect is in the list |
| Rotation conditions that join a resource with a missing aura | The engine refused them |
| A stealthed rogue opens from behind and then fights in front | Ambush and Garrote could not open a solo fight |
| Fire Nova deals the damage of the rank the shaman knows | It dealt rank 5's 245 at every level: 33 is right at level 20 |

Its tests are `tests/justac_*.rs` (`cargo test --test justac_wand` and so on).

## Regenerate the patch

    git diff --full-index 02a5dd8769c598a4eaf25e921e2c8ca59fedec1a -- . > justac.patch
