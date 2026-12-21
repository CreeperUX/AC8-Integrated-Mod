"""Check a shipped AceCombat8.exe against the native address tables, read-only.

Usage: python tools/verify_build.py <path to AceCombat8.exe>

Reads native/src/helmet_selection.h and native/src/native_camera.h and checks, for every build row:
  helmet  SelectTarget entry bytes, player release call-site bytes, rel32 self-consistency
  camera  manager vtable slot 241 -> update, update/cache entry bytes, actor+0x19 fingerprint,
          and that the neighbouring vtable slots are code
The exe's PE identity (TimeDateStamp, SizeOfImage) must match a row. When it matches none -- i.e. the game
updated again -- the script scans the whole image for each signature and prints where it can be re-anchored,
so a new row can be written without guessing. Exit code 0 only when the running exe's row passes every check.
"""
import hashlib, json, re, struct, sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SELECT = bytes([0x48, 0x89, 0x5c, 0x24, 0x18, 0x55, 0x57, 0x41, 0x57, 0x48, 0x83, 0xec, 0x20,
                0xf3, 0x0f, 0x10, 0x81, 0xfc, 0x06, 0x00, 0x00])
CALLER = bytes([0x48, 0x8b, 0x8b, 0xe8, 0x1a, 0, 0, 0x45, 0x33, 0xc9, 0x45, 0x33, 0xc0, 0x33, 0xd2, 0xe8])
UPDATE = bytes([0x48, 0x8B, 0xC4, 0x48, 0x89, 0x58, 0x18, 0x57, 0x48, 0x81, 0xEC, 0x40, 0x01, 0, 0])
CACHE = bytes([0x48, 0x8D, 0x81, 0xA0, 0x14, 0, 0, 0xC3])
ACTOR = bytes([0x48, 0x8B, 0x81, 0xA0, 0x01, 0, 0])


def src_root():
    """Repository layout, the packaged source copy under source/MouseAim, or that copy's src/."""
    for rel in ("native", "source/MouseAim", "src"):
        if (ROOT / rel / "src/helmet_selection.h").is_file() or (ROOT / rel / "helmet_selection.h").is_file():
            return ROOT / rel
    raise SystemExit("helmet_selection.h not found under native/src or source/MouseAim/src")


def rows(path, name):
    text = (src_root() / path).read_text(encoding="utf-8")
    body = re.search(name + r"\[\]\s*=\s*\{(.*?)\};", text, re.S).group(1)
    out = []
    for m in re.finditer(r"\{([^{}]*)\}", body):
        vals = [int(x.strip(), 0) for x in m.group(1).split(",") if x.strip()]
        out.append(vals)
    return out


class Image:
    def __init__(self, data):
        self.d = data
        pe = struct.unpack_from("<I", data, 0x3C)[0]
        self.stamp = struct.unpack_from("<I", data, pe + 8)[0]
        self.num_sections = struct.unpack_from("<H", data, pe + 6)[0]
        self.opt_size = struct.unpack_from("<H", data, pe + 20)[0]
        opt = pe + 24
        self.size_of_image = struct.unpack_from("<I", data, opt + 56)[0]
        self.base = struct.unpack_from("<Q", data, opt + 24)[0]
        sec = opt + self.opt_size
        self.sections = []
        for i in range(self.num_sections):
            o = sec + i * 40
            name = data[o:o + 8].rstrip(b"\0").decode("latin1")
            vsize, vaddr, rsize, raddr = struct.unpack_from("<IIII", data, o + 8)
            chars = struct.unpack_from("<I", data, o + 36)[0]
            self.sections.append((name, vaddr, vsize, raddr, rsize, chars))
        self.exec_ranges = [(v, v + vs) for _, v, vs, _, _, ch in self.sections if ch & 0x20000000]

    def rva_to_off(self, rva):
        for name, vaddr, vsize, raddr, rsize, ch in self.sections:
            if vaddr <= rva < vaddr + max(vsize, rsize):
                return raddr + (rva - vaddr)
        raise ValueError("RVA %X not mapped" % rva)

    def off_to_rva(self, off):
        for name, vaddr, vsize, raddr, rsize, ch in self.sections:
            if raddr <= off < raddr + rsize:
                return vaddr + (off - raddr)
        return None

    def is_code(self, rva):
        return any(a <= rva < b for a, b in self.exec_ranges)

    def find_all(self, sig, limit=64):
        hits, start = [], 0
        while len(hits) < limit:
            i = self.d.find(sig, start)
            if i < 0:
                break
            r = self.off_to_rva(i)
            if r is not None:
                hits.append(r)
            start = i + 1
        return hits

    def at(self, rva, n):
        o = self.rva_to_off(rva)
        return self.d[o:o + n]


def check_row(img, helmet_row, camera_row):
    checks = []
    _, _, select, site = helmet_row
    checks.append({"check": "helmet.select", "rva": hex(select), "ok": img.at(select, len(SELECT)) == SELECT})
    checks.append({"check": "helmet.site", "rva": hex(site), "ok": img.at(site, len(CALLER)) == CALLER})
    rel = struct.unpack_from("<i", img.at(site + 0x10, 4))[0]
    checks.append({"check": "helmet.site.rel32", "ok": site + 0x14 + rel == select,
                   "call_target": hex(site + 0x14 + rel)})
    _, _, vtable, update, cache, actor = camera_row
    checks.append({"check": "camera.update", "rva": hex(update), "ok": img.at(update, len(UPDATE)) == UPDATE})
    checks.append({"check": "camera.cache", "rva": hex(cache), "ok": img.at(cache, len(CACHE)) == CACHE})
    checks.append({"check": "camera.actor+0x19", "rva": hex(actor + 0x19), "ok": img.at(actor + 0x19, len(ACTOR)) == ACTOR})
    slot = struct.unpack_from("<Q", img.at(vtable + 241 * 8, 8))[0]
    checks.append({"check": "camera.vtable[241]", "ok": slot == img.base + update, "slot_value": hex(slot)})
    around = []
    for i in range(241 - 3, 241 + 4):
        v = struct.unpack_from("<Q", img.at(vtable + i * 8, 8))[0]
        around.append({"slot": i, "rva": hex(v - img.base) if v >= img.base else None,
                       "code": v >= img.base and img.is_code(v - img.base)})
    checks.append({"check": "camera.vtable.neighbours", "ok": all(x["code"] for x in around), "slots": around})
    return checks


def yaw_hits(img):
    header = (src_root() / "src/yaw_signature.h").read_text(encoding="utf-8")
    def arr(name):
        m = re.search(name + r"\[\]\s*=\s*\{(.*?)\};", header, re.S)
        return bytes(int(x, 16) for x in re.findall(r"0x([0-9a-fA-F]{2})", m.group(1)))
    code, mask = arr("yawCode"), arr("yawMask")
    anchor = code[:41]
    hits, start = [], 0
    while True:
        i = img.d.find(anchor, start)
        if i < 0:
            break
        if all(not mask[k] or img.d[i + k] == code[k] for k in range(len(code))):
            r = img.off_to_rva(i)
            if r is not None:
                hits.append(r)
        start = i + 1
    return [hex(h) for h in hits]


def scan_unknown(img):
    """The exe matches no row: show where each anchor signature occurs and how to pick the camera row."""
    report = {}
    for key, sig in (("helmet.select", SELECT), ("helmet.site", CALLER), ("camera.update", UPDATE),
                     ("camera.cache", CACHE), ("camera.actor+0x19", ACTOR)):
        hits = img.find_all(sig)
        info = {"hits": [hex(h) for h in hits[:8]], "count": len(hits)}
        if key == "helmet.site":
            good = []
            for h in hits:
                rel = struct.unpack_from("<i", img.at(h + 0x10, 4))[0]
                target = h + 0x14 + rel
                if img.at(target, len(SELECT)) == SELECT:
                    good.append({"site": hex(h), "select": hex(target)})
            info["rows_with_matching_entry"] = good
        if key == "camera.update":
            in_vtable = []
            for upd in hits:
                pat = struct.pack("<Q", img.base + upd)
                start = 0
                while True:
                    i = img.d.find(pat, start)
                    if i < 0:
                        break
                    start = i + 1
                    r = img.off_to_rva(i)
                    if r is None:
                        continue
                    vt = r - 241 * 8
                    try:
                        around = [struct.unpack_from("<Q", img.at(vt + k * 8, 8))[0] for k in range(0, 8)]
                    except ValueError:
                        continue
                    if all(v >= img.base and img.is_code(v - img.base) for v in around):
                        in_vtable.append({"update": hex(upd), "vtable": hex(vt)})
            info["slot241_vtables"] = in_vtable
        if key == "camera.actor+0x19":
            entries = []
            for h in hits:
                actor = h - 0x19
                o = img.rva_to_off(actor)
                pad = img.d[max(0, o - 4):o]
                entries.append({"actor": hex(actor), "aligned16": actor % 16 == 0,
                                "cc_padding": pad.endswith(b"\xcc"), "starts_e9_thunk": img.d[o] == 0xE9})
            info["candidates"] = entries
        report[key] = info
    report["yaw_masked_hits"] = yaw_hits(img)
    return report


def main():
    if len(sys.argv) != 2:
        sys.exit("usage: verify_build.py <path to AceCombat8.exe>")
    exe = Path(sys.argv[1])
    data = exe.read_bytes()
    img = Image(data)
    helmet_rows = rows("src/helmet_selection.h", "builds")
    camera_rows = rows("src/native_camera.h", "camera_builds")
    out = {
        "exe": str(exe), "size": len(data), "sha256": hashlib.sha256(data).hexdigest().upper(),
        "TimeDateStamp": hex(img.stamp), "SizeOfImage": hex(img.size_of_image), "ImageBase": hex(img.base),
        "yaw_masked_hits": yaw_hits(img),
    }
    helmet_row = next((r for r in helmet_rows if r[0] == img.stamp and r[1] == img.size_of_image), None)
    camera_row = next((r for r in camera_rows if r[0] == img.stamp and r[1] == img.size_of_image), None)
    if helmet_row and camera_row:
        out["build_row"] = {"helmet": [hex(x) for x in helmet_row], "camera": [hex(x) for x in camera_row]}
        out["checks"] = check_row(img, helmet_row, camera_row)
        out["all_ok"] = all(c["ok"] for c in out["checks"]) and len(out["yaw_masked_hits"]) == 1
    else:
        out["build_row"] = None
        out["all_ok"] = False
        out["note"] = "No table row matches this executable; anchors below are where a new row can be derived."
        out["scan"] = scan_unknown(img)
    print(json.dumps(out, indent=2, ensure_ascii=False))
    sys.exit(0 if out["all_ok"] else 1)


if __name__ == "__main__":
    main()
