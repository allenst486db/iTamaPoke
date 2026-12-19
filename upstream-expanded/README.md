# upstream-expanded/

`upstream/` (the git submodule) is pinned to **socquique/TamaPoke**, the base
firmware this whole port is built from. This folder is a **plain vendored
copy** (not a submodule) of the game-logic files from a different, separate
fork:

**[ShadowEnemyx/TamaPoke](https://github.com/ShadowEnemyx/TamaPoke), branch
`tamapoke-expanded-update`, commit `6dc9db3` (2026-08-21).** MIT licensed —
see `LICENSE` in this folder. Credited in socquique's own README under
"Community forks" as **TamaPoke — Expanded**.

## Local modification: `nick` holds 23 bytes, not 11

`pet.h`'s `char nick[12]` became `char nick[24]`. The rename keyboard in
this port can type Hangul (`Sources/Core/hangul.cpp`), and a Korean
syllable is 3 bytes of UTF-8 — 11 usable bytes fit only three of them,
which is too short for most nicknames. 23 bytes fit seven.

Nothing else changes: ASCII names behave exactly as before, `Pet::rename`
still truncates on `sizeof(nick) - 1`, and an existing save loads into the
front of the wider buffer because `prefs.getString` copies up to the size
it is given. A save written here and then opened by an unmodified build
would truncate a long name, which only matters if you move a save between
this port and the firmware.

## Local modification: `neglectTicks` is saved

`Pet::save`/`load` gained one key, `negl`. Upstream keeps `neglectTicks` --
the count of consecutive minutes with all four bars at zero, which is what
arms the runaway ending after 60 of them -- in RAM only, so it restarts at
zero every boot. On the board that reads as "the runaway needs an hour with
the device switched on", which is a fair rule for hardware.

It is not a fair rule for a web app. Closing an installed PWA destroys the
WASM module outright, so the counter reset on every close and the sad
ending was unreachable in practice: it would have taken an unbroken hour
with the app in the foreground and every bar already at zero. Persisting it
puts the browser back on the same footing as the phone app, whose process
merely suspends and therefore kept the counter across a close anyway.

Saves stay compatible in both directions: `getUChar("negl", 0)` means a save
from an unmodified build simply starts the counter at zero, and an
unmodified build ignores the extra key.

## Local modification: neglect accrues while the app is shut

`Pet::syncClock`'s catch-up loop now advances `neglectTicks` exactly as
`tick()` does. Upstream leaves it out on purpose -- *"sin descuidos ni
escapadas en ausencia"* -- and on the board that is the kind rule: absence
there means the power went out, which is not the player's doing.

On a phone absence is the normal state. The app is shut nearly all the time,
so the same line quietly changed the runaway ending's condition from "an
hour of neglect" into "an hour of holding the app open and watching it",
which is not something anyone does on purpose. Measured on a replay of a
phone-shaped usage pattern, arming the ending wanted 78-108 minutes of
screen time; with this it wants 17-29, and the last hour passes on the wall
clock the way it does on hardware.

This cannot punish someone for going away. The mercy floor above is
untouched, so bars left alone stop at 15 and never reach zero by themselves
-- the run can only begin once all four are already flat, which takes
repeated visits that fed the creature nothing. A fortnight away and a single
visit still finds it hungry at 15 with the counter at zero.

## Local modification: the dex runs to 386, not 151

These files are otherwise vendored verbatim, with four deliberate exceptions
(this one, the `nick` widening, the `neglectTicks` save and the neglect
accrual above).
`dex.h` has been extended from the fork's 151 species to **386** (gen 1-3),
with the extra rows transcribed from a third fork,
[DylanPDao/TamaPoke](https://github.com/DylanPDao/TamaPoke) (`dex.h`, commit
`35cbad6`), which already carries a gen 1-3 table. That fork is MIT licensed
like the others.

Only the species list grew. Specifically:

- **Rows 1-151 keep the fork's own stats, types, rarity and biome.** The one
  thing taken from DylanPDao's gen-1 rows is the six cross-gen evolutions
  whose targets exist here: Golbat to Crobat, Onix to Steelix, Chansey to
  Blissey, Seadra to Kingdra, Scyther to Scizor, Porygon to Porygon2. Its
  other gen-1 differences were not: it also makes Pikachu, Clefairy and
  Jigglypuff `R_EVO` so they stop hatching from eggs once their gen-2 babies
  exist, and that changes how those species are obtained rather than what
  they can become. Six more of its gen-1 evolutions point at gen 4
  (Magneton, Lickitung, Rhydon, Tangela, Electabuzz, Magmar) and are left
  as final forms here for the same reason as the gen 2-3 ones below.
- Rows 152-386 are converted into *this* table's column order and its
  narrower `DexEntry` (the fork has no special-attack/defence columns, and
  the battle engine here does not use them, so they are dropped).
- 12 of the new species evolve into gen 4 (Togetic to Togekiss, Sneasel to
  Weavile, and so on). Those targets do not exist at 386, so their
  `evolvesTo` is cleared -- they are final forms in this build rather than
  dangling pointers.
- Localized names for the new rows come from PokeAPI. The six language rows
  keep their gen-1 contents exactly as they were, including the hand-written
  fixes there (`NIDORAN F`, `FARFETCHD`, `MR. MIME`).

`evolvesTo` widened from `uint8_t` to `uint16_t` for numbers above 255, and
`pet.h`'s three dex bitmaps are now sized from `DEX_COUNT` rather than a
literal 19 bytes. An existing save keeps everything it had: the store copies
`min(stored, sizeof)` bytes, so a 19-byte bitmap loads into the front of the
wider one and the rest starts empty.

## Local modification: the dex runs to 1025 (gen 1-9)

On top of the 386 above, rows 387-1025 are generated from PokeAPI's CSV
data (`pokemon_species`, `pokemon_species_names`, `pokemon_stats`,
`pokemon_types`, `pokemon_evolution`) by `Scripts/extend_dex.py`, which
follows the rules the gen 2-3 rows turn out to use (checked against them:
every gen 2-3 base species gets the same rarity this rule gives it):

- **Rarity.** Legendary/mythical base species -> `R_LEGENDARIO`; other
  base species with capture rate <= 45 -> `R_RARO`, the rest `R_COMUN`;
  evolved forms `R_EVO`. A secondary branch of a split evolution (the
  table has one `evolvesTo` per row) is `R_RARO`, so it can still hatch --
  as Espeon/Umbreon already do; Leafeon, Glaceon and Sylveon join them.
- **Evolution level.** The level-up level when there is one; otherwise 20
  out of a baby, 30 for a first evolution, 40 for a second.
- **Accent colour and biome** come from the primary type, using whatever
  the existing rows most often pair with that type.
- **Names** are uppercase with accents folded to ASCII, like every
  existing row; PT uses EN (PokeAPI has no Portuguese species names), like
  rows 152-386.
- **Rows 1-386 are unchanged** except for the evolutions the section above
  had to clear because their targets didn't exist yet: 23 of them are
  restored (Magneton -> Magnezone, Togetic -> Togekiss, Sneasel ->
  Weavile, ...). Evolutions that only happen from a regional form
  (Farfetch'd -> Sirfetch'd, Qwilfish -> Overqwil, Corsola -> Cursola,
  Linoone -> Obstagoon, Mr. Mime -> Mr. Rime) are left out; those species
  hatch as side branches instead.

Two things outside the table had to follow: `pet.cpp`'s egg picker
collected at most 80 candidates per rarity tier in dex order, so with
hundreds per tier the later generations could never hatch -- it now
considers every species of the tier. And the starter picker offers every
generation's trio (9 pages).

## Why a plain copy, not a submodule

The fork's `pet.cpp` defines the same `class Pet` as `upstream/pet.cpp` --
they're the same class lineage, one built on top of the other. A build can
only compile one definition, so `pet.h`/`pet.cpp` from `upstream/` and this
folder are **never both in `project.yml`'s `sources:` at once** -- whichever
one is listed there is the one the app actually runs on. Right now that's
this folder, because the features below only exist in the fork.

## Why only these ten files

The fork adds a lot -- IMU step-counting (`imu.cpp`), synthesized
per-species chirps (`species_chirp.cpp`). None of that is ported here. Only
what's needed for the features that *are* ported (Personality page, Daily
goals page, Box/collection page, the Pokédex All/Raised/Caught filter, the
wild-battle system, the catch minigame, and expeditions) was pulled in:

- `pet.h` / `pet.cpp` -- the extended `Pet` class. A strict superset of
  `upstream/pet.h`/`.cpp`: everything the base port's Objective-C++ bridge
  (`Sources/Core/TPPet.mm`) already calls still compiles unchanged against
  this version. Also where the expedition state and methods live --
  expeditions didn't need a file of their own.
- `battle.h` / `battle.cpp` -- the turn-based wild-battle engine (stats,
  type effectiveness, the attack/dodge/rest turn resolver). Self-contained;
  its only dependency is `dex.h`. Bridged from `Sources/Core/TPBattle.mm`,
  a separate facade from `TPPet.mm` that owns the live `BattleRuntime`.
- `i18n.h` / `i18n.cpp` -- likewise a superset string table (now including
  the battle/expedition strings this port actually uses).
- `dex.h` -- same 151-entry table, with `type1`/`type2` fields added (used
  by the Pokédex detail view, Box rows, and battle type-effectiveness to
  print/compute a creature's type).
- `dayphase.h` -- tiny, pure helper (`currentDayPhase()`'s dependency) for
  the Daily page's morning/day/evening/night label.
- `time_utils.h` -- tiny deadline-comparison helpers `pet.h` depends on.
- `audio.h` -- adds new `Sfx` enum entries (`pet.cpp`/`battle.cpp` call
  `sfxPlay(SFX_DAILY_GOAL)` etc.); the original ten entries keep the same
  values, so `Sources/Shared/TPAudio.swift`'s effect table is unaffected.
  Only the header is vendored -- `Sources/Core/AudioStub.mm` (the
  no-hardware stub) already implements every function this header declares.

`imu.cpp`, `imu.h`, `species_chirp.cpp`, `species_chirp.h` are **not**
vendored -- nothing in these ten files references them, so leaving them out
doesn't break the build.
