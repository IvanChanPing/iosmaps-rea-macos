#!/usr/bin/env python3
"""convert.py — make the decrypted Google Maps iPhone app bundle installable in an Apple Silicon iOS Simulator.

Same header change as EthanArbuckle/simforge platform_changer.m, written in Python:
  * deletes Watch/ (watchOS app, fat Mach-O), PlugIns/ (widgets/extensions not needed), SC_Info/
  * for every thin arm64 Mach-O in the bundle: sets LC_BUILD_VERSION platform -> 7 (IOSSIMULATOR), minos/sdk -> 14.0
  * refuses (exit 1) if any Mach-O is still encrypted, is fat, or has no LC_BUILD_VERSION, so nothing fails silently
Codesigning is NOT done here (needs macOS codesign); the workflow signs ad-hoc afterwards.
Usage: python3 convert.py <path/to/maps.app>
Tested on the box against archive.org item decrypt-download-com.google.Maps, version 26.33.1 (all Mach-O decrypted).
"""
import os, plistlib, shutil, struct, sys

LC_BUILD_VERSION, LC_ENC64 = 0x32, 0x2C
PLATFORM_IOSSIMULATOR, V14 = 7, 0x000E0000

def patch_plist(path):
    """canonical simforge flow: main + framework Info.plist must declare iPhoneSimulator (keep original XML/binary format)."""
    with open(path, "rb") as f: raw = f.read()
    d = plistlib.loads(raw)
    if d.get("CFBundleSupportedPlatforms") == ["iPhoneSimulator"]:
        print(f"plist already iPhoneSimulator: {path}"); return
    old = d.get("CFBundleSupportedPlatforms")
    d["CFBundleSupportedPlatforms"] = ["iPhoneSimulator"]
    with open(path, "wb") as f:
        plistlib.dump(d, f, fmt=plistlib.FMT_XML if raw.startswith(b"<?xml") else plistlib.FMT_BINARY)
    print(f"patched {path}: CFBundleSupportedPlatforms {old} -> ['iPhoneSimulator']")

def patch(path):
    with open(path, "r+b") as f:
        h = f.read(32)
        magic, cpu, _, _, ncmds, _ = struct.unpack("<IiIIII", h[:24])
        if struct.unpack(">I", h[:4])[0] == 0xCAFEBABE:
            raise SystemExit(f"FAT binary (thin it with lipo first): {path}")
        if magic != 0xFEEDFACF or cpu != 0x0100000C:
            raise SystemExit(f"not a thin arm64 Mach-O: {path} magic={magic:#x} cpu={cpu:#x}")
        off, done = 32, False
        for _ in range(ncmds):
            f.seek(off); cmd, size = struct.unpack("<II", f.read(8))
            if cmd == LC_ENC64:
                f.seek(off + 16)
                if struct.unpack("<I", f.read(4))[0] != 0:
                    raise SystemExit(f"still encrypted (cryptid!=0): {path}")
            if cmd == LC_BUILD_VERSION:
                f.seek(off + 8); old = struct.unpack("<III", f.read(12))
                f.seek(off + 8); f.write(struct.pack("<III", PLATFORM_IOSSIMULATOR, V14, V14)); done = True
                print(f"converted {path}: platform/minos/sdk {old} -> (7, 14.0, 14.0)")
            off += size
        if not done:
            raise SystemExit(f"no LC_BUILD_VERSION (not handled): {path}")

def main(app):
    for sub in ("Watch", "PlugIns", "SC_Info"):
        p = os.path.join(app, sub)
        if os.path.isdir(p): shutil.rmtree(p); print(f"removed {p}")
    n = 0
    for root, _, files in os.walk(app):
        for fn in files:
            p = os.path.join(root, fn)
            if os.path.islink(p): continue
            with open(p, "rb") as f: m = f.read(4)
            if m in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe"):
                patch(p); n += 1
    main_plist = os.path.join(app, "Info.plist")
    if os.path.isfile(main_plist): patch_plist(main_plist)
    for root, dirs, files in os.walk(app):
        for d in dirs:
            if d.endswith(".framework"):
                ip = os.path.join(root, d, "Info.plist")
                if os.path.isfile(ip): patch_plist(ip)
    print(f"OK {n} Mach-O files converted")

if __name__ == "__main__":
    main(sys.argv[1])
