#!/usr/bin/env python3
"""Offline KanjiVG data (CC BY-SA 3.0). Pass a pinned codeload tar.gz or fetch it."""
import base64
import importlib.util
import json
from pathlib import Path
import re
import sys
import urllib.request
import xml.etree.ElementTree as ET
import tarfile

sys.dont_write_bytecode = True
spec = importlib.util.spec_from_file_location("kana", Path(__file__).with_name("generate-kana-templates.py"))
kana = importlib.util.module_from_spec(spec)
spec.loader.exec_module(kana)


def simplify(points):
    # Keep bends and hooks to within half a 1/255 cell unit.
    if len(points) <= 2:
        return points
    start, vector = points[0], points[-1] - points[0]

    def distance(p):
        t = min(1, max(0, ((p - start) / vector).real)) if vector else 0
        return abs(p - start - t * vector)

    index = max(range(1, len(points) - 1), key=lambda i: distance(points[i]))
    if distance(points[index]) < 0.5 / 255:
        return [start, points[-1]]
    return simplify(points[:index + 1])[:-1] + simplify(points[index:])


def encode(svg):
    data = bytearray()
    for node in ET.fromstring(svg).iter("{http://www.w3.org/2000/svg}path"):
        points = simplify([complex(p["x"], p["y"]) for p in kana.sample_path(node.attrib["d"])])
        data.append(len(points))
        for p in points:
            data.extend(max(0, min(255, round(v * 255))) for v in (p.real, p.imag))
    assert data
    return base64.b64encode(data).decode()


def main():
    archive = Path(sys.argv[1]) if len(sys.argv) > 1 else Path("/tmp") / f"kanjivg-{kana.REVISION}.tar.gz"
    if not archive.exists():
        urllib.request.urlretrieve(f"https://codeload.github.com/KanjiVG/kanjivg/tar.gz/{kana.REVISION}", archive)
    existing = json.loads((kana.ROOT / "App/CourseTemplates.json").read_text())
    symbols = {glyph["symbol"] for glyph in existing["glyphs"]}
    library = {}
    with tarfile.open(archive, "r:gz") as source:
        for member in source:
            name = member.name
            match = re.fullmatch(rf"kanjivg-{kana.REVISION}/kanji/([0-9a-f]+)\.svg", name)
            if not match:
                continue
            code = int(match[1], 16)
            if not (0x3041 <= code <= 0x30ff or 0x3400 <= code <= 0x9fff or 0x20000 <= code <= 0x323af):
                continue
            if chr(code) not in symbols:
                library[chr(code)] = encode(source.extractfile(member).read())
    assert len(library) > 5000
    (kana.ROOT / "App/StrokeLibrary.json").write_text(json.dumps(library, ensure_ascii=False, indent=1) + "\n")
    print(len(library), "additional symbols")


if __name__ == "__main__":
    main()
