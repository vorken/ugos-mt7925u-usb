# SPDX-License-Identifier: MIT
"""Align a base kernel .config with the NAS's real module lists.

Maps every module path in modules.order (=m) / modules.builtin (=y) to the CONFIG symbol that builds it
(from the obj-$(CONFIG_X) += name.o lines in the kernel Makefiles), sets those symbols, and turns OFF
symbols the base config builds as modules but the NAS does not have at all (they can change struct layouts,
e.g. NF_CONNTRACK adds sk_buff fields). Usage: align.py SRC modules.order modules.builtin .config
"""
import os
import re
import sys

src, order_path, builtin_path, cfg_path = sys.argv[1:5]

obj_to_sym = {}
sym_objs = {}
pat = re.compile(r'obj-\$\((CONFIG_\w+)\)\s*[:+]?=\s*([^\n#]*)')
for root, _dirs, files in os.walk(src):
    for f in files:
        if f not in ('Makefile', 'Kbuild'):
            continue
        with open(os.path.join(root, f), errors='ignore') as fh:
            text = fh.read().replace('\\\n', ' ')
        for sym, objs in pat.findall(text):
            for o in objs.split():
                if o.endswith('.o'):
                    rel = os.path.normpath(os.path.relpath(os.path.join(root, o[:-2]), src))
                    obj_to_sym.setdefault(rel, sym)
                    sym_objs.setdefault(sym, set()).add(rel)


def mod_paths(path):
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if line.endswith('.ko'):
                yield os.path.normpath(line.split('kernel/', 1)[-1][:-3])


want, unmapped = {}, 0
for kind, path in (('m', order_path), ('y', builtin_path)):
    for p in mod_paths(path):
        if p in obj_to_sym:
            want[obj_to_sym[p]] = kind
        else:
            unmapped += 1

with open(cfg_path) as fh:
    lines = fh.read().splitlines()

out, seen, turned_off = [], set(), 0
for line in lines:
    m = re.match(r'^(CONFIG_\w+)=(.*)$', line) or re.match(r'^# (CONFIG_\w+) is not set', line)
    sym = m.group(1) if m else None
    if sym and sym in want:
        out.append(f'{sym}={want[sym]}')
        seen.add(sym)
    elif sym and line.endswith('=m') and sym in sym_objs:
        out.append(f'# {sym} is not set')  # base builds it as a module, the NAS has no such module
        turned_off += 1
    else:
        out.append(line)
out += [f'{k}={v}' for k, v in want.items() if k not in seen]

with open(cfg_path, 'w') as fh:
    fh.write('\n'.join(out) + '\n')

n_m = sum(v == 'm' for v in want.values())
print(f'align: set {len(want)} symbols from NAS lists (m={n_m}, y={len(want) - n_m}), '
      f'turned off {turned_off} module symbols the NAS lacks, {unmapped} NAS modules not mapped')
