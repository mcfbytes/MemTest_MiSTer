#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""addrreg.py SYN_RPT CLEARBOX_DIR ALLOW: Warning 20223 on files outside sys/ and ip/, one line per block RAM.

Quartus Prime Pro moves a register that only addresses a RAM into that RAM (20223): its power-up value is then unknown.
  loads every clock   the RAM's own register follows the next clock: harmless
  HELD                it has a clock enable or address stall: unknown until the first load, a fault if a read comes before
                      it. The register needs a reset, or the array registers ((* ramstyle = "logic" *))
  not in the netlist  no such RAM was built
ALLOW lists the ones looked at, FILE RAM a line (basename, the RAM's last name as printed). Lists only; always exits 0
when the report can be read.
"""
import glob
import os
import re
import sys


def main():
    syn, box, allow = sys.argv[1:4]
    ok = set()
    if os.path.exists(allow):
        with open(allow, encoding='utf-8') as f:
            for l in f:
                w = l.split('#')[0].split()
                if len(w) == 2:
                    ok.add(tuple(w))
    ent, warn = {}, {}
    with open(syn, encoding='utf-8', errors='replace') as f:
        for l in f:
            m = re.search(r";\s+(sys_top\|\S+?)_rtl_\d+\|auto_generated\s+;\s+(\S+)\s+;", l)
            if m:
                ent.setdefault(m[1], set()).add(m[2])
            if not l.startswith('Warning (20223)'):
                continue
            m = re.search(r"register '(.+?)(?:_\d+)?(?:\[\d+\])?' has been absorbed into RAM '(.+?)' .*?File: (\S+) Line: (\d+)", l)
            if not m:
                print('  cannot read: ' + l.rstrip())
                continue
            reg, ram, path, line = m.groups()
            path = path[3:] if path.startswith('/w/') else path
            if path.startswith(('sys/', 'ip/')) or not ram.startswith('sys_top|emu|'):
                continue
            warn.setdefault(ram, (reg, path or '-', line))
    new = 0
    for ram, (reg, path, line) in sorted(warn.items()):
        ports = ''
        for e in ent.get(ram, ()):
            t = sorted(glob.glob(os.path.join(box, '*', e + '.tdf')), key=os.path.getmtime)
            if t:
                with open(t[-1], encoding='utf-8', errors='replace') as f:
                    ports += ' ' + ' '.join(w for w in f.readline().split() if '=' not in w)
            else:
                ports += ' ?'
        if ram not in ent:
            how = 'not in the netlist'
        elif re.search(r'\baddressstall_|\bclocken\d', ports):
            how = 'HELD until its first load'
        elif '?' in ports.split():
            how = 'no clearbox text'
        else:
            how = 'loads every clock'
        name = (os.path.basename(path) or '-', ram.split('|')[-1])
        seen = name in ok
        new += not seen
        print('  %s %s: address register %s (%s:%s), %s%s' % (name[0], name[1], reg, path, line, how, ', allowed' if seen else ''))
    print('%d block RAMs of core files hold an address register without a sure power-up value, %d not in %s' % (len(warn), new, allow))


main()
