#!/usr/bin/env python3
"""Extends upstream-expanded/dex.h from 386 species to the
full National Dex (1025, gen 1-9), from PokeAPI's CSV data.

Rows 1-386 are kept exactly as they are, except for one thing the README of
upstream-expanded/ calls out: species whose evolution targets a later gen had
`evolvesTo` cleared "because those targets do not exist at 386". Now that they
exist, those evolutions are restored (Magneton -> Magnezone, Togetic ->
Togekiss, ...), and only when the existing row says "final form".

New rows (387-1025) follow the rules the gen 2-3 rows turn out to follow
(checked against them, 0 mismatches for base species):
  - legendary/mythical with no pre-evolution -> R_LEGENDARIO
  - other species with no pre-evolution: capture rate <= 45 -> R_RARO,
    otherwise R_COMUN (these are the ones that hatch from eggs)
  - evolutions that only happen from a regional form are left out (see
    REGIONAL_ONLY); those species hatch as R_RARO instead
  - evolved forms -> R_EVO, except a secondary branch of a split evolution,
    which the table cannot express (one evolvesTo per row) -> R_RARO, so it
    can still hatch and be raised
  - evolveLevel: the level-up level when there is one, otherwise 20 for a
    baby, 30 for a first evolution, 40 for a second
  - stats/types: PokeAPI's current data; accent colour and biome: whatever
    the existing table most often uses for that primary type
  - names: uppercase, accents folded to ASCII (as the existing rows do);
    PT has no PokeAPI names and uses EN, exactly like rows 152-386
Usage:
  python3 Scripts/extend_dex.py <dir with PokeAPI csv files>
(run once, against the 386-species dex.h; the output is what is committed)
CSV source: https://github.com/PokeAPI/pokeapi/tree/master/data/v2/csv
"""
import csv
import os
import re
import sys
import unicodedata
from collections import Counter, defaultdict

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DEX_H = os.path.join(ROOT, "upstream-expanded", "dex.h")
TARGET = 1025
# Evolutions that only exist from a *regional* form (Galarian Farfetch'd ->
# Sirfetch'd, Hisuian Qwilfish -> Overqwil, ...). The table has one form per
# species, so these are not wired as evolutions; the species themselves still
# hatch (as R_RARO side branches).
REGIONAL_ONLY = {862, 863, 864, 865, 866, 867, 903, 904}

TYPE_NAMES = {
    1: "TYPE_NORMAL", 2: "TYPE_FIGHTING", 3: "TYPE_FLYING", 4: "TYPE_POISON",
    5: "TYPE_GROUND", 6: "TYPE_ROCK", 7: "TYPE_BUG", 8: "TYPE_GHOST",
    9: "TYPE_STEEL", 10: "TYPE_FIRE", 11: "TYPE_WATER", 12: "TYPE_GRASS",
    13: "TYPE_ELECTRIC", 14: "TYPE_PSYCHIC", 15: "TYPE_ICE", 16: "TYPE_DRAGON",
    17: "TYPE_DARK", 18: "TYPE_FAIRY",
}
# dex.h's Lang order: ES, EN, FR, DE, IT, PT, KO  ->  PokeAPI language ids
LANG_IDS = [7, 9, 5, 6, 8, None, 3]

ROW_RE = re.compile(
    r'^  \{ "((?:[^"\\]|\\.)*)", (\d+), (\d+), (R_\w+|0), (0x[0-9A-Fa-f]+), (\d+), (\d+), (\d+), (\d+), '
    r'(TYPE_\w+), (TYPE_\w+), (\d+) \},  // (\d+)(.*)$', re.M)


def fold(name, korean=False):
    if korean:
        return name
    n = name.replace("♀", " H").replace("♂", " M").replace("’", "").replace("'", "")
    n = unicodedata.normalize("NFKD", n)
    n = "".join(ch for ch in n if not unicodedata.combining(ch))
    n = n.replace("é", "E").upper()
    n = n.encode("ascii", "ignore").decode()
    return re.sub(r"\s+", " ", n).strip()


def cstr(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def main():
    if len(sys.argv) < 2:
        sys.exit(__doc__)
    D = sys.argv[1]
    rd = lambda f: list(csv.DictReader(open(os.path.join(D, f), encoding="utf-8")))
    species = {int(r["id"]): r for r in rd("pokemon_species.csv")}
    names = defaultdict(dict)
    for r in rd("pokemon_species_names.csv"):
        names[int(r["pokemon_species_id"])][int(r["local_language_id"])] = r["name"]
    stats = defaultdict(dict)
    for r in rd("pokemon_stats.csv"):
        stats[int(r["pokemon_id"])][int(r["stat_id"])] = int(r["base_stat"])
    types = defaultdict(dict)
    for r in rd("pokemon_types.csv"):
        types[int(r["pokemon_id"])][int(r["slot"])] = int(r["type_id"])
    evo_level = {}
    for r in rd("pokemon_evolution.csv"):
        if r["evolution_trigger_id"] == "1" and r["minimum_level"]:
            sid = int(r["evolved_species_id"])
            lv = int(r["minimum_level"])
            evo_level[sid] = min(lv, evo_level.get(sid, 999))

    src = open(DEX_H, encoding="utf-8").read()
    old_count = int(re.search(r"^#define DEX_COUNT\s+(\d+)", src, re.M).group(1))
    rows = {}
    for m in ROW_RE.finditer(src):
        rows[int(m.group(13))] = list(m.groups())
    assert len(rows) == old_count + 1, (len(rows), old_count)
    name_block = re.search(r"static const char \*const DEX_NAMES\[DEX_LANG_COUNT\]\[DEX_COUNT \+ 1\] = \{\n(.*?)\n\};", src, re.S)
    lang_rows = re.findall(r'^  \{ (.*) \},$', name_block.group(1), re.M)
    assert len(lang_rows) == 7
    lang_names = [re.findall(r'"((?:[^"\\]|\\.)*)"', r) for r in lang_rows]
    assert all(len(l) == old_count + 1 for l in lang_names)

    # Most common accent/biome per primary type in the existing table.
    acc, bio = defaultdict(Counter), defaultdict(Counter)
    for i, r in rows.items():
        if i == 0:
            continue
        acc[r[9]][r[4]] += 1
        bio[r[9]][r[11]] += 1
    accent_for = {t: c.most_common(1)[0][0] for t, c in acc.items()}
    biome_for = {t: c.most_common(1)[0][0] for t, c in bio.items()}

    children = defaultdict(list)
    for sid in range(1, TARGET + 1):
        p = species[sid]["evolves_from_species_id"]
        if p:
            children[int(p)].append(sid)

    def parent(sid):
        p = species[sid]["evolves_from_species_id"]
        return int(p) if p else 0

    def level_for(child):
        if child in evo_level:
            return evo_level[child]
        par = parent(child)
        if species[par]["is_baby"] == "1":
            return 20
        return 40 if parent(par) else 30

    def primary_child(sid):
        kids = sorted(k for k in children.get(sid, []) if k not in REGIONAL_ONLY)
        if not kids:
            return 0
        lv = [k for k in kids if k in evo_level]
        return lv[0] if lv else kids[0]

    def type_of(sid, slot):
        t = types[sid].get(slot)
        return TYPE_NAMES[t] if t else "TYPE_NONE"

    restored = []
    # 1) restore cross-gen evolutions on the old rows that were cut off
    for sid in range(1, old_count + 1):
        r = rows[sid]
        if int(r[1]) != 0 or sid == 133:  # Eevee keeps its own random branch
            continue
        child = primary_child(sid)
        if child > old_count:
            r[1] = str(child)
            r[2] = str(level_for(child))
            restored.append(f"{r[0]}->{child}")

    # 2) new rows
    for sid in range(old_count + 1, TARGET + 1):
        sp = species[sid]
        par = parent(sid)
        legendary = sp["is_legendary"] == "1" or sp["is_mythical"] == "1"
        if not par:
            rarity = "R_LEGENDARIO" if legendary else ("R_RARO" if int(sp["capture_rate"]) <= 45 else "R_COMUN")
        else:
            prim = primary_child(par) if par != 133 else 0
            rarity = "R_EVO" if prim == sid else "R_RARO"
        child = primary_child(sid)
        st = stats[sid]
        t1 = type_of(sid, 1)
        en = names[sid].get(9, sp["identifier"])
        rows[sid] = [
            fold(en), str(child), str(level_for(child) if child else 0), rarity,
            accent_for.get(t1, "0x8C4D"), str(st[1]), str(st[2]), str(st[3]), str(st[6]),
            t1, type_of(sid, 2), biome_for.get(t1, "0"), str(sid), "",
        ]
        for li, lid in enumerate(LANG_IDS):
            raw = names[sid].get(lid) if lid else None
            if not raw:
                raw = en
            lang_names[li].append(fold(raw, korean=(li == 6 and lid in names[sid])))

    # 3) Eevee's later eeveelutions are side branches too: make them hatchable
    #    like Espeon/Umbreon are (Eevee's own evolution stays 134-136 random).
    # (already handled: par == 133 -> R_RARO)

    out = []
    head, rest = src.split("static const DexEntry DEX_TBL", 1)
    head = re.sub(r"^#define DEX_COUNT\s+\d+", f"#define DEX_COUNT {TARGET}", head, flags=re.M)
    out.append(head)
    out.append("static const DexEntry DEX_TBL[DEX_COUNT + 1] = {\n")
    for sid in range(0, TARGET + 1):
        r = rows[sid]
        t2 = r[10]
        tn = lambda t: t.replace("TYPE_", "").lower()
        comment = r[13] if sid <= old_count else f" {tn(r[9])}" + (f"/{tn(t2)}" if t2 != "TYPE_NONE" else "")
        out.append(f'  {{ {cstr(r[0]) if sid > old_count else chr(34) + r[0] + chr(34)}, {r[1]}, {r[2]}, {r[3]}, {r[4]}, '
                   f"{r[5]}, {r[6]}, {r[7]}, {r[8]}, {r[9]}, {r[10]}, {r[11]} }},  // {sid}{comment}\n")
    out.append("};\n")
    after = rest.split("};\n", 1)[1]  # text between DEX_TBL and DEX_NAMES
    pre_names, post_names = after.split(name_block.group(0), 1)
    out.append(pre_names)
    out.append("static const char *const DEX_NAMES[DEX_LANG_COUNT][DEX_COUNT + 1] = {\n")
    labels = ["ES", "EN", "FR", "DE", "IT", "PT", "KO"]
    for lab, l in zip(labels, lang_names):
        out.append(f"  // {lab}\n")
        out.append("  { " + ", ".join(cstr(x) if i > old_count else f'"{x}"' for i, x in enumerate(l)) + " },\n")
    out.append("};")
    out.append(post_names)
    open(DEX_H, "w", encoding="utf-8").write("".join(out))

    rc = Counter(rows[s][3] for s in range(old_count + 1, TARGET + 1))
    print(f"dex.h: {old_count} -> {TARGET} species; new rows by rarity: {dict(rc)}")
    print(f"restored cross-gen evolutions ({len(restored)}): {', '.join(restored)}")


if __name__ == "__main__":
    main()
