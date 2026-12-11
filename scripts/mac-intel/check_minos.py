#!/usr/bin/env python3
"""Report the minimum macOS version required by every Mach-O file under a folder.

usage: check_minos.py ROOT --max 11.7 [--strict SUBSTR ...]

Files whose path contains one of the --strict substrings FAIL the check when they need a newer
macOS than --max. All other files only produce a warning (third-party code such as VLC or FFmpeg).
Exit code 1 if a strict file is too new.
"""
import argparse, os, struct, sys

LC_VERSION_MIN_MACOSX = 0x24
LC_BUILD_VERSION = 0x32
CPU_X86_64 = 0x01000007

def ver(x):
    return ((x >> 16) & 0xFFFF, (x >> 8) & 0xFF, x & 0xFF)

def read_macho(path):
    with open(path, 'rb') as f:
        head = f.read(8)
        if len(head) < 8:
            return None
        magic_be = struct.unpack('>I', head[:4])[0]
        base = 0
        if magic_be in (0xCAFEBABE, 0xCAFEBABF):  # fat
            f.seek(4)
            n = struct.unpack('>I', f.read(4))[0]
            if n > 8:
                return None
            found = False
            for _ in range(n):
                if magic_be == 0xCAFEBABE:
                    cpu, sub, off, size, align = struct.unpack('>iIIII', f.read(20))
                else:
                    cpu, sub, off, size, align, _r = struct.unpack('>iIQQII', f.read(32))
                if cpu & 0xFFFFFFFF == CPU_X86_64:
                    base, found = off, True
                    break
            if not found:
                return None
        f.seek(base)
        hdr = f.read(32)
        if len(hdr) < 32 or struct.unpack('<I', hdr[:4])[0] != 0xFEEDFACF:
            return None
        cpu = struct.unpack('<i', hdr[4:8])[0]
        ncmds, sizeofcmds = struct.unpack('<II', hdr[16:24])
        if sizeofcmds > 4 << 20:
            return None
        cmds = f.read(sizeofcmds)
    off, result = 0, None
    for _ in range(ncmds):
        if off + 8 > len(cmds):
            break
        cmd, size = struct.unpack('<II', cmds[off:off + 8])
        if cmd == LC_VERSION_MIN_MACOSX:
            result = ver(struct.unpack('<I', cmds[off + 8:off + 12])[0])
        elif cmd == LC_BUILD_VERSION:
            _platform, minos, _sdk = struct.unpack('<III', cmds[off + 8:off + 20])
            result = ver(minos)
        if size == 0:
            break
        off += size
    return cpu & 0xFFFFFFFF, result

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument('root')
    ap.add_argument('--max', default='11.7')
    ap.add_argument('--strict', nargs='*', default=[])
    a = ap.parse_args()
    limit = tuple(int(x) for x in a.max.split('.'))
    limit = (limit + (0, 0, 0))[:3]
    total = bad_strict = bad_soft = 0
    highest = {}
    for dp, _dn, files in os.walk(a.root):
        for name in files:
            p = os.path.join(dp, name)
            if os.path.islink(p) or not os.path.isfile(p):
                continue
            try:
                r = read_macho(p)
            except OSError:
                continue
            if not r:
                continue
            cpu, minos = r
            if cpu != CPU_X86_64 or minos is None:
                continue
            total += 1
            rel = os.path.relpath(p, a.root)
            if minos > limit:
                strict = any(s in rel for s in a.strict)
                tag = 'FAIL' if strict else 'WARN'
                print(f'{tag}: {rel} needs macOS {".".join(map(str, minos))}')
                if strict:
                    bad_strict += 1
                else:
                    bad_soft += 1
            top = rel.split(os.sep)[0:4]
            key = '/'.join(top[:3])
            if minos > highest.get(key, (0, 0, 0)):
                highest[key] = minos
    print(f'Checked {total} x86_64 Mach-O files (limit macOS {a.max}).')
    for k in sorted(highest, key=lambda k: highest[k], reverse=True)[:12]:
        print('  highest in', k, '=', '.'.join(map(str, highest[k])))
    if bad_strict:
        print(f'ERROR: {bad_strict} file(s) we build need a newer macOS than {a.max}.')
        return 1
    if bad_soft:
        print(f'NOTE: {bad_soft} third-party file(s) report a newer minimum than {a.max}; they may still run.')
    return 0

if __name__ == '__main__':
    sys.exit(main())
