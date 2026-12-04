# SPDX-License-Identifier: MIT
"""Safety gate: do the freshly built mt76 modules match the running NAS kernel?

Checks, all against data copied from the NAS:
  1. vermagic of every built module == the NAS's mt76 vermagic.
  2. every kernel struct/union the new modules use has the SAME size and member offsets as in the
     NAS's BTF (vmlinux + mac80211 + cfg80211). mt76's own structs are excluded (they are replaced together).
  3. every symbol the new modules import exists in the NAS kernel (/proc/kallsyms).
Exit 0 = PASS, 1 = FAIL. Usage: compare.py <built mt76 dir> <nas dir>
"""
from __future__ import annotations

import glob
import os
import re
import subprocess
import sys

Layout = tuple[int | None, tuple[tuple[str, int, int, int], ...]]
EMBEDS: dict[str, set[str]] = {}  # struct -> struct/union types it contains BY VALUE (from the built DWARF)
KEY_TYPES = ('struct module', 'struct sk_buff', 'struct ieee80211_hw', 'struct ieee80211_vif',
             'struct ieee80211_sta', 'struct wiphy', 'struct net_device', 'struct urb', 'struct usb_device')


def run(cmd: list[str]) -> str:
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0 and not r.stdout:
        print(f'  ! {" ".join(cmd)} failed: {r.stderr.strip()[:300]}')
    return r.stdout


def same_members(a: tuple, b: tuple) -> bool:
    """Equal offsets/sizes; names must match unless one side could not be parsed ('?')."""
    return len(a) == len(b) and all(
        x[1:] == y[1:] and (x[0] == y[0] or '?' in (x[0], y[0])) for x, y in zip(a, b))


def parse_pahole(text: str, embeds: dict[str, set[str]] | None = None) -> dict[str, Layout]:
    """struct/union name -> (size, ((member, byte_off, bit_off, size), ...)) for named top-level types."""
    res: dict[str, Layout] = {}
    cur: str | None = None
    size: int | None = None
    items: list[tuple[str, int, int, int]] = []
    for line in text.splitlines():
        if cur is None:
            m = re.match(r'^(struct|union) (\w+) \{', line)
            if m:
                cur, size, items = f'{m.group(1)} {m.group(2)}', None, []
            continue
        if line.startswith('}'):
            res.setdefault(cur, (size, tuple(items)))
            cur = None
            continue
        m = re.search(r'/\*\s*size:\s*(\d+)', line)
        if m:
            size = int(m.group(1))
            continue
        m = re.search(r'/\*\s*(\d+)(?::\s*(\d+))?\s+(\d+)\s*\*/\s*$', line)
        if m:
            code = re.sub(r'__attribute__\(\((?:[^()]|\([^()]*\))*\)\)\s*', '', line.split('/*')[0])
            e = re.match(r'^\t+(struct|union) (\w+)\s+\w+', code)  # any depth: nested anonymous blocks too
            if embeds is not None and e and '*' not in code:
                embeds.setdefault(cur, set()).add(f'{e.group(1)} {e.group(2)}')
            n = re.search(r'\(\*\s*(\w+)\)', code) or re.search(r'(\w+)\s*(?:\[[^\]]*\])*\s*(?::\s*\d+)?\s*;', code)
            items.append((n.group(1) if n else '?', int(m.group(1)), int(m.group(2) or 0), int(m.group(3))))
    return res


def main() -> int:
    built_dir, nas = sys.argv[1], sys.argv[2]
    kos = sorted(glob.glob(os.path.join(built_dir, '**', '*.ko'), recursive=True))
    ok = True

    # 1. vermagic
    want_vm = open(os.path.join(nas, 'vermagic.txt')).read().strip()
    bad_vm = [k for k in kos if run(['modinfo', '-F', 'vermagic', k]).strip() != want_vm]
    print(f'[vermagic] NAS="{want_vm}" -> {"OK" if not bad_vm else "MISMATCH in " + str(len(bad_vm)) + " modules"}')
    if bad_vm:
        print('   built has: "' + run(['modinfo', '-F', 'vermagic', bad_vm[0]]).strip() + '"')
        ok = False

    # same module set as the NAS has?
    nas_mods = {os.path.basename(l.strip()) for l in open(os.path.join(nas, 'mt76-modules.txt')) if l.strip()}
    our_mods = {os.path.basename(k) for k in kos}
    if nas_mods != our_mods:
        print(f'[module set] NAS-only: {sorted(nas_mods - our_mods)}  new-only: {sorted(our_mods - nas_mods)}')
        if nas_mods - our_mods:
            ok = False  # an old in-tree mt76 module would load against the new core -> unsafe
    else:
        print(f'[module set] same {len(our_mods)} modules as the NAS')

    # 2. struct layouts
    btf = os.path.join(nas, 'btf')
    kernel: dict[str, Layout] = parse_pahole(run(['pahole', '-F', 'btf', os.path.join(btf, 'vmlinux')]))
    for mod in ('mac80211', 'cfg80211'):
        for k, v in parse_pahole(run(['pahole', '-F', 'btf', '--btf_base', os.path.join(btf, 'vmlinux'),
                                      os.path.join(btf, mod)])).items():
            kernel.setdefault(k, v)
    # `kernel` holds only vmlinux/mac80211/cfg80211 types, so mt76's own structs never enter the comparison.
    ours: dict[str, Layout] = {}
    for k in kos:
        for name, lay in parse_pahole(run(['pahole', '-F', 'dwarf', k]), EMBEDS).items():
            ours.setdefault(name, lay)
    print(f'[layouts] NAS kernel types: {len(kernel)}, types in new modules: {len(ours)}')
    common = sorted(n for n in ours if n in kernel)
    size_bad = [n for n in common if ours[n][0] != kernel[n][0]]
    memb_bad = [n for n in common if n not in size_bad and not same_members(ours[n][1], kernel[n][1])]
    bad = set(size_bad) | set(memb_bad)
    # kernel types that mt76's own structs contain by value (transitively): a mismatch there corrupts memory
    own = [n for n in ours if n not in kernel]
    embedded: set[str] = set()
    todo = [t for o in own for t in EMBEDS.get(o, ())]
    while todo:
        t = todo.pop()
        if t not in embedded:
            embedded.add(t)
            todo.extend(EMBEDS.get(t, ()))
    critical = sorted(bad & embedded)
    print(f'[layouts] compared {len(common)} kernel types: size mismatches {len(size_bad)}, member mismatches {len(memb_bad)}')
    print(f'[layouts] kernel types embedded by value in mt76 structs: {len(embedded & set(common))}, '
          f'of them MISMATCHED (critical): {len(critical)} {critical}')
    print('[layouts] key types: ' + ', '.join(
        f'{t.split()[1]}={"BAD" if t in bad else "ok" if t in common else "n/a"}' for t in KEY_TYPES))
    for n in sorted(bad):
        a, b = kernel[n][1], ours[n][1]
        na, nb = {x[0] for x in a} - {'?'}, {x[0] for x in b} - {'?'}
        tag = 'CRIT' if n in critical else 'size' if n in size_bad else 'memb'
        print(f'   {tag} {n}: NAS {kernel[n][0]} built {ours[n][0]} | only NAS: {sorted(na - nb)[:8]} | only built: {sorted(nb - na)[:8]}')
        offs_a = {x[0]: x[1] for x in a if x[0] != '?'}
        shifted = [f'{x[0]}({offs_a[x[0]]}->{x[1]})' for x in b if x[0] in offs_a and offs_a[x[0]] != x[1]]
        print(f'        shared members at a different offset: {len(shifted)} {shifted[:10]}')
        if tag == 'CRIT':  # exact placement of NAS-only members, to reproduce them in a header patch
            for i, x in enumerate(a):
                if x[0] in na - nb:
                    prev = a[i - 1][0] if i else '-'
                    print(f'        NAS-only member {x[0]} @ offset {x[1]} size {x[3]}, after {prev}')
    if critical or len(common) < 50 or any(t in bad for t in KEY_TYPES):
        ok = False

    # 3. symbols
    kall = set(open(os.path.join(nas, 'kallsyms.txt')).read().split())
    undef: set[str] = set()
    defined: set[str] = set()
    for k in kos:
        for line in run(['nm', k]).splitlines():
            parts = line.split()
            if len(parts) == 2 and parts[0] == 'U':
                undef.add(parts[1])
            elif len(parts) == 3:
                defined.add(parts[2])
    missing = sorted(undef - defined - kall)
    print(f'[symbols] imported {len(undef)}, missing in NAS kernel: {len(missing)} {missing[:20]}')
    if missing:
        ok = False

    print('RESULT: ' + ('PASS - safe to try loading' if ok else 'FAIL - do NOT install'))
    return 0 if ok else 1


if __name__ == '__main__':
    sys.exit(main())
