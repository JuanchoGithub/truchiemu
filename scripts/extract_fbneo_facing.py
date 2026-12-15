#!/usr/bin/env python3
"""Extract player-facing RAM rules from the FBNeo training-mode Lua files.

The FBNeo training mode defines one small function per game:

    function playerOneFacingLeft() return rb(0x108131)==0 end

This script reads those functions, resolves the address expressions, and
writes a compact rule table for TruchiEmu:

    TruchiEmu/Resources/FightData/facing_index.json

A rule is one of these shapes:

    {"addr": N, "left": [0]}                     byte equals one of the values
    {"addr": N, "mask": M}                       (byte & M) != 0
    {"addr": N, "mask": M, "eq": V}              (byte & M) == V
    {"deref": A, "delta": D, "left": [0]}        read dword at A, add D, test
    {"xor": [A, B], "mask": M, "eq": V}          (b[A] ^ b[B]) & M == V
    {"table": [..], "charAddr": A, "charBase": 1, "left": [0]}
                                                 b[A] - 1 indexes the table
    {"p1x": A, "p2x": B, "width": 2, "cmp": "ge"}
                                                 compare the two X positions

The addresses are CPU addresses. The runtime masks them with (ramSize - 1)
on the RAM block that the core exposes, unless the entry sets an explicit
`ramMask` (Midway Wolf Unit). `ramBase` adds an offset inside the block for
drivers that put other RAM before the work RAM (Fuuki FG-3). `byteMode`
selects the dword byte order (`word16` for 68K/34010 work RAM, `byte3` for
the CPS3 byte array).

Usage:
    python3 scripts/extract_fbneo_facing.py [--verify]

--verify prints every rule so a human can compare it with the Lua source.
"""

import argparse
import json
import os
import re
import sys
import urllib.request

REPO_RAW = "https://raw.githubusercontent.com/peon2/fbneo-training-mode/master/games/{0}/{0}.lua"
REPO_FILE = "https://raw.githubusercontent.com/peon2/fbneo-training-mode/master/{0}"
CACHE_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".facing_cache")
OUTPUT = os.path.join(
    os.path.dirname(os.path.abspath(__file__)),
    "..", "TruchiEmu", "Resources", "FightData", "facing_index.json",
)

GAMES = """
aliencha aof aof2 aof3 asurabld asurabus avengrgs bloodstm bloodwar breakrev
cybots dankuga daraku dbz2 dinorex doubledr dstlk fatfursp fatfury1 fatfury2
fatfury3 fightfev galaxyfg garou gowcaizr gundamex hippodrm hsf2 jchan jchan2
jojo jojoba kabukikl karnovr kf2k5uni kizuna kof2000 kof2001 kof2002 kof2003
kof94 kof95 kof96 kof97 kof98 kof99 lastblad lastbld2 martmast matrim msgundam
msh mshvsf mvsc mwarr ninjamas nwarr rabbit ragnagrd rbff1 rbff2 rbffspec redearth
ringdest rotd samsh5sp samsho samsho2 samsho3 samsho4 samsho5 schmeisr sf sf2
sf2ce sfa sfa2 sfa3 sfiii sfiii2 sfiii3 sfiii3ws sgemf slammast ssf2 ssf2t svc
teot timekill tkdensho trstar umk3 vhunt2 viofight vsav vsav2 wakuwak7 wh1 wh2
wh2j whp xmcota xmvsf
""".split()

HEX = r"0[xX][0-9a-fA-F]+"
NUM = r"(?:" + HEX + r"|\d+)"


# ---------------------------------------------------------------- fetching


def _cache_path(name):
    return os.path.join(CACHE_DIR, name.replace("/", "__") + ".lua")


def fetch(game):
    os.makedirs(CACHE_DIR, exist_ok=True)
    path = _cache_path(game)
    if os.path.exists(path):
        with open(path, "r", encoding="utf-8", errors="replace") as f:
            return f.read()
    url = REPO_RAW.format(game)
    try:
        with urllib.request.urlopen(url, timeout=30) as r:
            text = r.read().decode("utf-8", errors="replace")
    except Exception as exc:  # noqa: BLE001
        print(f"  ! {game}: fetch failed ({exc})")
        return None
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    return text


def fetch_path(path):
    os.makedirs(CACHE_DIR, exist_ok=True)
    key = path.replace("/", "__")
    local = _cache_path(key)
    if os.path.exists(local):
        with open(local, "r", encoding="utf-8", errors="replace") as f:
            return f.read()
    try:
        with urllib.request.urlopen(REPO_FILE.format(path), timeout=30) as r:
            text = r.read().decode("utf-8", errors="replace")
    except Exception:  # noqa: BLE001
        return None
    with open(local, "w", encoding="utf-8") as f:
        f.write(text)
    return text


def load_source(game, depth=0):
    """Return the game file with its dofile/require parents prepended."""
    if depth > 3:
        return None
    text = fetch(game)
    if text is None:
        return None
    prefix = []
    for dep in re.findall(r'(?:dofile|require)\s*\(\s*"([^"]+)"\s*\)', text):
        dep = dep.replace("\\", "/")
        if dep.endswith(".lua"):
            dep = dep[:-4]
        parts = dep.split("/")
        parent = parts[1] if len(parts) >= 2 and parts[0] == "games" else None
        if parent and parent != game:
            parent_text = load_source(parent, depth + 1)
            if parent_text:
                prefix.append(parent_text)
        elif parent is None:
            continue
    return "\n".join(prefix + [text])


# ---------------------------------------------------------------- tables


def strip_comments(text):
    return "\n".join(line.split("--", 1)[0] for line in text.split("\n"))


def matching_brace(text, start):
    depth = 0
    for i in range(start, len(text)):
        if text[i] == "{":
            depth += 1
        elif text[i] == "}":
            depth -= 1
            if depth == 0:
                return i
    return -1


def split_top_level(body):
    parts, depth, current = [], 0, []
    for ch in body:
        if ch in "{(":
            depth += 1
        elif ch in "})":
            depth -= 1
        if ch == "," and depth == 0:
            parts.append("".join(current))
            current = []
        else:
            current.append(ch)
    parts.append("".join(current))
    return [p.strip() for p in parts if p.strip()]


def brace_depths(text):
    depths, depth = [], 0
    for ch in text:
        depths.append(depth)
        if ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
    return depths


def parse_tables(text):
    """Collect table literals assigned at the top level (depth 0) only."""
    tables = {}
    pattern = re.compile(
        r"(?:^|\n)[ \t]*(?:local\s+)?([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)\s*=\s*\{"
    )
    depths = brace_depths(text)
    for m in pattern.finditer(text):
        if depths[m.start(1)] != 0:
            continue
        names = [n.strip() for n in m.group(1).split(",")]
        pos = m.end() - 1
        for name in names:
            if pos >= len(text) or text[pos] != "{":
                break
            end = matching_brace(text, pos)
            if end < 0:
                break
            body = text[pos + 1:end]
            tables[name] = parse_table_body(body)
            # advance past the closing brace and an optional comma
            pos = end + 1
            while pos < len(text) and text[pos] in " \t":
                pos += 1
            if pos < len(text) and text[pos] == ",":
                pos += 1
                while pos < len(text) and text[pos] in " \t\n\r":
                    pos += 1
            else:
                break
    return tables


def parse_table_body(body):
    fields = {}
    positional = []
    for part in split_top_level(body):
        if "=" in part and not part.startswith("["):
            key, _, value = part.partition("=")
            fields[key.strip()] = value.strip()
        elif part.startswith("["):
            continue
        else:
            positional.append(part.strip())
    if positional and not fields:
        return {"__list__": positional}
    return fields


def parse_loops(text, tables):
    """Handle `for ... do player[name] = player.uid + offset` patterns."""
    m = re.search(
        r"for\s+_\s*,\s*(\w+)\s+in\s+pairs\(\s*\{([^}]*)\}\s*\)\s*do\s*"
        r"for\s+(\w+)\s*,\s*(\w+)\s+in\s+pairs\(\s*(\w+)\s*\)\s*do\s*"
        r"\w+\s*\[\s*\w+\s*\]\s*=\s*\w+\.uid\s*\+\s*\w+",
        text,
    )
    if not m:
        return
    offset_table = m.group(5)
    offsets = tables.get(offset_table)
    if not offsets:
        return
    for name in [n.strip() for n in m.group(2).split(",")]:
        table = tables.get(name)
        if not table:
            continue
        for field in offsets:
            if field.startswith("__"):
                continue
            table.setdefault(field, f"{name}.uid + {offset_table}.{field}")


# ---------------------------------------------------------------- resolve


def find_assignment(text, name):
    pattern = re.compile(
        r"(?:^|\n)\s*(?:local\s+)?" + re.escape(name) + r"\s*=\s*(.+?)\s*(?:\n|$)"
    )
    found = None
    for m in pattern.finditer(text):
        expr = m.group(1).strip()
        if expr and expr != name:
            found = expr
    return found


class Resolver:
    def __init__(self, text, tables):
        self.text = text
        self.tables = tables

    def resolve(self, expr, seen=None):
        if expr is None:
            return None
        seen = seen or set()
        expr = expr.strip()
        while expr.startswith("(") and expr.endswith(")") and matching_brace(
            expr.replace("(", "{").replace(")", "}"), 0
        ) == len(expr) - 1:
            expr = expr[1:-1].strip()

        # pointer read: rdw(expr)
        m = re.fullmatch(r"rdw\s*\(\s*(.+?)\s*\)", expr)
        if m:
            inner = self.resolve(m.group(1), seen)
            if isinstance(inner, tuple):
                return inner
            if inner is None:
                return None
            return ("deref", inner, 0)

        # table field: X.Y
        m = re.fullmatch(r"([A-Za-z_]\w*)\.([A-Za-z_]\w*)", expr)
        if m and m.group(1) in self.tables:
            field = self.tables[m.group(1)].get(m.group(2))
            if field is not None:
                return self.resolve(field, seen)

        # sum of terms
        if "+" in expr:
            total, pointer = 0, None
            for term in expr.split("+"):
                sub = self.resolve(term.strip(), seen)
                if sub is None:
                    return None
                if isinstance(sub, tuple):
                    if pointer is not None:
                        return None
                    pointer = sub
                else:
                    total += sub
            if pointer is not None:
                return ("deref", pointer[1], pointer[2] + total)
            return total

        if re.fullmatch(HEX, expr):
            return int(expr, 16)
        if re.fullmatch(r"\d+", expr):
            return int(expr)

        if expr in seen:
            return None
        seen.add(expr)
        return self.resolve(find_assignment(self.text, expr), seen)


# ---------------------------------------------------------------- rules


def function_body(text, name):
    m = re.search(
        r"function\s+_?" + name + r"\s*\(\s*\)([\s\S]*?)\nend", text, re.IGNORECASE
    )
    return m.group(1) if m else None


def byte_expr(expr, resolver):
    """Resolve an address expression to a rule fragment, or None."""
    value = resolver.resolve(expr)
    if value is None:
        return None
    if isinstance(value, tuple):
        frag = {"deref": value[1]}
        if value[2]:
            frag["delta"] = value[2]
        return frag
    return {"addr": value}


def parse_test(body, resolver, tables):
    """Return a rule dict for a facing-left test, or None."""
    flat = " ".join(body.split())

    # xor of two bytes: bit.band(bit.bxor(rb(A), rb(B)), M) == V
    m = re.search(
        r"bit\.band\s*\(\s*bit\.bxor\s*\(\s*rb\s*\((.+?)\)\s*,\s*rb\s*\((.+?)\)\s*\)"
        r"\s*,\s*(" + HEX + r"|\d+)\s*\)\s*==\s*(" + HEX + r"|\d+)",
        body,
    )
    if m:
        a, b = resolver.resolve(m.group(1)), resolver.resolve(m.group(2))
        if isinstance(a, int) and isinstance(b, int):
            return {
                "xor": [a, b],
                "mask": int(m.group(3), 0),
                "eq": int(m.group(4), 0),
            }

    # character-indexed table: rb(NAME[IDX])
    m = re.search(r"rb\s*\(\s*(\w+)\s*\[\s*(\w+)\s*\]\s*\)", body)
    if m:
        table = tables.get(m.group(1), {}).get("__list__")
        index_expr = find_assignment(resolver.text, m.group(2))
        if table and index_expr:
            mi = re.fullmatch(r"rb\s*\(\s*(.+?)\s*\)\s*([+-]\s*\d+)?", index_expr)
            if mi:
                char = resolver.resolve(mi.group(1))
                base = int(mi.group(2).replace(" ", "")) if mi.group(2) else 0
                if isinstance(char, int):
                    addrs = [resolver.resolve(v) for v in table]
                    if all(isinstance(a, int) for a in addrs):
                        rule = {"table": addrs, "charAddr": char, "charBase": base}
                        values = re.findall(r"==\s*(" + NUM + r")", body)
                        if values:
                            rule["left"] = sorted({int(v, 0) for v in values})
                        return rule

    # position comparison: rw(A) >= rw(B)
    m = re.search(
        r"rw\s*\(\s*(.+?)\s*\)\s*(>=|<=|>|<)\s*rw\s*\(\s*(.+?)\s*\)", body
    )
    if m:
        a, b = resolver.resolve(m.group(1)), resolver.resolve(m.group(3))
        if isinstance(a, int) and isinstance(b, int):
            return {
                "p1x": a,
                "p2x": b,
                "width": 2,
                "cmp": {">=": "ge", ">": "gt", "<=": "le", "<": "lt"}[m.group(2)],
            }

    # position comparison written as a subtraction: rw(A) - rw(B) > 0
    m = re.search(
        r"rw\s*\(\s*(.+?)\s*\)\s*-\s*rw\s*\(\s*(.+?)\s*\)\s*>\s*0", body
    )
    if m:
        a, b = resolver.resolve(m.group(1)), resolver.resolve(m.group(2))
        if isinstance(a, int) and isinstance(b, int):
            return {"p1x": a, "p2x": b, "width": 2, "cmp": "gt"}

    # bit test: bit.band(rb(x), M) or AND(rb(x), M)
    m = re.search(
        r"(?:bit\.band|AND)\s*\(\s*rb\s*\((.+?)\)\s*,\s*(" + HEX + r"|\d+)\s*\)"
        r"(?:\s*==\s*(" + HEX + r"|\d+))?",
        body,
    )
    if m:
        frag = byte_expr(m.group(1), resolver)
        if frag is None:
            return None
        frag["mask"] = int(m.group(2), 0)
        if m.group(3) is not None:
            frag["eq"] = int(m.group(3), 0)
        return frag

    # equality list: rb(x)==V or rb(x)==V2
    values = re.findall(r"rb\s*\((.+?)\)\s*==\s*(" + NUM + r")", body)
    if values:
        frag = byte_expr(values[0][0], resolver)
        if frag is None:
            return None
        frag["left"] = sorted({int(v, 0) for _, v in values})
        return frag

    return None


# The runtime maps a CPU address onto the RAM block that the core exposes as
# RETRO_MEMORY_SYSTEM_RAM. FBNeo picks one BurnArea per driver:
#
#   CPS1/CPS2   "CpsRamFF"  at 0xFF0000, size 0x10000
#   NeoGeo      "68K RAM"   at 0x100000, size 0x10000 (or 0x100000 with a hack)
#   CPS3        "Main RAM"  at 0x02000000, size 0x80000
#   Midway Wolf "All RAM"   starts with the 4 MB 34010 work RAM
#
# The first three blocks start at a multiple of their size, so masking the CPU
# address by `size - 1` gives the offset. The Midway block also holds palette,
# VRAM and DMA after the work RAM, so its size is not a power of two; the
# extractor writes an explicit `ramMask` (0x3FFFFF) for those games.
#
# `byteMode` selects how the CPU byte is taken from a dword load:
#   word16  16-bit 68K/34010 work RAM stored as host-order words (default)
#   byte3   CPS3 byte array, FBNeo reads `RamMain[address ^ 3]`
CPS_MIN = 0x00F00000
CPS_MAX = 0x00FFFFFF
NEOGEO_MIN = 0x00100000
NEOGEO_MAX = 0x001FFFFF
CPS3_MIN = 0x02000000
CPS3_MAX = 0x0207FFFF
MIDWAY_WOLF_MIN = 0x01000000
MIDWAY_WOLF_MAX = 0x013FFFFF
MIDWAY_WOLF_MASK = 0x3FFFFF

# Fuuki FG-3 (`asurabld`, `asurabus`). The core exposes the driver's "AllRam"
# block, which holds the video registers (0x400), the shared RAM (0x10) and the
# Z80 RAM (0x1000) before the 0x20000-byte 68K work RAM at 0x400000. The block
# is not a power of two, so the extractor writes an explicit `ramMask`
# (0x1FFFF, the work RAM size) and `ramBase` (0x1410) so the runtime adds the
# preamble after masking. The 68K words are stored swapped, like CPS1/CPS2.
FUUKI_MIN = 0x00400000
FUUKI_MAX = 0x0041FFFF
FUUKI_MASK = 0x1FFFF
FUUKI_BASE = 0x1410
FUUKI_GAMES = {"asurabld", "asurabus"}

# Games of the FBNeo NeoGeo driver that have a training-mode file.
NEOGEO_GAMES = {
    "aof2", "aof3", "breakrev", "doubledr", "fatfursp", "fatfury1", "fatfury2", "fatfury3",
    "fightfev", "galaxyfg", "garou", "gowcaizr", "kabukikl", "karnovr", "kf2k5uni", "kof2000",
    "kof2001", "kof2002", "kof2003", "kof94", "kof95", "kof96", "kof97", "kof98",
    "kof99", "lastblad", "lastbld2", "matrim", "ninjamas", "ragnagrd", "rbff1", "rbff2",
    "rbffspec", "rotd", "samsh5sp", "samsho", "samsho2", "samsho3", "samsho4", "samsho5",
    "svc", "teot", "wakuwak7", "wh1", "wh2", "wh2j", "whp",
}

# Rules that the Lua table cannot express. `ssf2t` uses the position compare
# from `games/ssf2t/memory_addresses.lua` (P1 base 0xFF844E, P2 base 0xFF884E,
# `pos_x` at +0x06). It must be explicit because MAME marks `ssf2t` as a clone
# of `ssf2`, and the two games do not share a player-state layout.
#
# The Midway Mortal Kombat games have no facing function in the training-mode
# Lua. The rule is a position compare through the per-player object pointer:
#   object byte = (rb32(ptr) >> 3) & 0x1FFFFF
#   X           = 16-bit word at object + 18
# P1 faces left when X1 > X2; P2 faces left when X1 <= X2, so the pair
# stays complementary when the two positions are equal. `byteSwap: false`
# because the TMS34010 work RAM is byte-addressable in the exposed block.
MANUAL_RULES = {
    "ssf2t": {
        "p1": {"p1x": 0xFF8454, "p2x": 0xFF8854, "width": 2, "cmp": "ge"},
        "p2": {"p1x": 0xFF8454, "p2x": 0xFF8854, "width": 2, "cmp": "lt"},
        "byteSwap": True,
    },
    "mk": {
        "p1": {"p1ptr": 0xA246, "p2ptr": 0xA2A2, "xoffset": 18, "ptrShift": 3, "cmp": "gt"},
        "p2": {"p1ptr": 0xA246, "p2ptr": 0xA2A2, "xoffset": 18, "ptrShift": 3, "cmp": "le"},
        "byteSwap": False,
        "ramMask": 0x1FFFFF,
    },
    "mk2": {
        "p1": {"p1ptr": 0xC044, "p2ptr": 0xC1BE, "xoffset": 18, "ptrShift": 3, "cmp": "gt"},
        "p2": {"p1ptr": 0xC044, "p2ptr": 0xC1BE, "xoffset": 18, "ptrShift": 3, "cmp": "le"},
        "byteSwap": False,
        "ramMask": 0x1FFFFF,
    },
    # Ultimate MK3 (Wolf Unit). The pointer target keeps the low 21 bits; the
    # exposed "All RAM" block uses `ramMask` 0x3FFFFF for direct addresses.
    "umk3": {
        "p1": {"p1ptr": 0xC13A, "p2ptr": 0xC2B0, "xoffset": 18, "ptrShift": 3, "cmp": "gt"},
        "p2": {"p1ptr": 0xC13A, "p2ptr": 0xC2B0, "xoffset": 18, "ptrShift": 3, "cmp": "le"},
        "byteSwap": False,
        "ramMask": 0x3FFFFF,
    },
}

# Regional names that share the parent's RAM layout but are not a direct MAME
# clone chain (the Zero/Alpha titles and the Asian sets).
#
# `sf2hf` is a root driver (no clone parent) and the training-mode repo has no
# file for it. Verified on the real core: the direction bytes are at CPU
# 0xFF83D0/0xFF86D0, the same addresses as `sf2ce`, and the pair stayed
# complementary with a real cross-up (0.983 over 800 frames).
ALIASES = {
    "sfz": "sfa",
    "sfzh": "sfa",
    "sfz2al": "sfa2",
    "sfz2alh": "sfa2",
    "sfz3": "sfa3",
    "sfz3j": "sfa3",
    "sf2hf": "sf2ce",
}


def rule_addresses(rule):
    for key in ("addr", "deref", "charAddr", "p1x", "p2x", "p1ptr", "p2ptr"):
        if key in rule:
            yield rule[key]
    for key in ("xor", "table"):
        for address in rule.get(key, []):
            yield address


def family_for(game, rule):
    """Return (ramMask, byteMode, ramBase) for a rule, or None when unknown."""
    addresses = list(rule_addresses(rule))
    if all(CPS_MIN <= address <= CPS_MAX for address in addresses):
        return (None, "word16", None)
    if game in NEOGEO_GAMES:
        if all(NEOGEO_MIN <= address <= NEOGEO_MAX for address in addresses):
            return (None, "word16", None)
        return None
    if all(CPS3_MIN <= address <= CPS3_MAX for address in addresses):
        return (None, "byte3", None)
    if all(MIDWAY_WOLF_MIN <= address <= MIDWAY_WOLF_MAX for address in addresses):
        return (MIDWAY_WOLF_MASK, "word16", None)
    if game in FUUKI_GAMES:
        if all(FUUKI_MIN <= address <= FUUKI_MAX for address in addresses):
            return (FUUKI_MASK, "word16", FUUKI_BASE)
        return None
    return None


def build_rule(text, tables, player):
    name = "playerOneFacingLeft" if player == 1 else "playerTwoFacingLeft"
    body = function_body(text, name)
    if body is None:
        return None, "no function"
    flat = " ".join(body.split())
    if "return false" in flat:
        return None, "returns false"
    if not flat.strip():
        return None, "empty function"
    rule = parse_test(body, Resolver(text, tables), tables)
    if rule is None:
        return None, "unsupported: " + flat[:80]
    return rule, None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--verify", action="store_true")
    args = ap.parse_args()

    games, skipped = {}, []
    for game in GAMES:
        if game in MANUAL_RULES:
            games[game] = MANUAL_RULES[game]
            if args.verify:
                print(f"{game:12} {MANUAL_RULES[game]}  (manual)")
            continue
        text = load_source(game)
        if text is None:
            skipped.append((game, "no file"))
            continue
        clean = strip_comments(text)
        tables = parse_tables(clean)
        parse_loops(clean, tables)
        p1, why1 = build_rule(clean, tables, 1)
        p2, why2 = build_rule(clean, tables, 2)
        if p1 is None or p2 is None:
            skipped.append((game, why1 or why2))
            continue
        family = family_for(game, p1)
        if family is None or family != family_for(game, p2):
            skipped.append((game, "RAM block not readable with the mask rule"))
            continue
        ramMask, byteMode, ramBase = family
        entry = {"p1": p1, "p2": p2, "byteSwap": True}
        if ramMask is not None:
            entry["ramMask"] = ramMask
        if ramBase is not None:
            entry["ramBase"] = ramBase
        if byteMode != "word16":
            entry["byteMode"] = byteMode
        games[game] = entry
        if args.verify:
            print(f"{game:12} p1={p1}  p2={p2}  mask={ramMask} base={ramBase} mode={byteMode}")

    # Add the manual rules that have no training-mode file of their own.
    for game, rule in MANUAL_RULES.items():
        if game not in games:
            games[game] = rule
            if args.verify:
                print(f"{game:12} {rule}  (manual)")

    # Add the regional names that are not a direct clone chain.
    for alias, target in ALIASES.items():
        if target in games and alias not in games:
            games[alias] = games[target]
            if args.verify:
                print(f"{alias:12} -> {target}  (alias)")

    # Keep the hand-maintained console table if the file already exists. The
    # extractor only knows the arcade (FBNeo) addresses.
    console = {}
    if os.path.exists(OUTPUT):
        try:
            with open(OUTPUT, "r", encoding="utf-8") as f:
                console = json.load(f).get("console", {}) or {}
        except (OSError, ValueError):
            console = {}

    payload = {
        "schemaVersion": 1,
        "source": "peon2/fbneo-training-mode (FBNeo Lua); RAM layout checked against the FBNeo libretro port",
        "note": "addr/deref/table/xor/p1x/p2x/p1ptr are CPU addresses of FBNeo CPS1/CPS2, CPS3, NeoGeo, Fuuki FG-3 and Midway games. The runtime masks them with (ramSize - 1) unless the entry sets ramMask, adds ramBase when the block holds other RAM before the work RAM, aligns the load, and reads the CPU byte from the dword according to byteMode. A p1ptr/p2ptr entry reads a TMS34010 object pointer, shifts it right by ptrShift, masks the low 21 bits, and compares the 16-bit word at xoffset. Drivers whose exposed RAM block does not fit these rules are omitted.",
        "arcade": dict(sorted(games.items())),
        "console": console,
    }
    os.makedirs(os.path.dirname(OUTPUT), exist_ok=True)
    with open(OUTPUT, "w", encoding="utf-8") as f:
        json.dump(payload, f, indent=2)
        f.write("\n")

    print(f"\nwrote {len(games)} games to {os.path.normpath(OUTPUT)}")
    print(f"skipped {len(skipped)}:")
    for game, why in skipped:
        print(f"  {game:12} {why}")
    return 0 if games else 1


if __name__ == "__main__":
    sys.exit(main())
