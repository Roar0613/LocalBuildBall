"""Download official equipment icons and build a 16x16 grayscale fingerprint index.

Source: https://game.gtimg.cn/images/yxzj/img201606/itemimg/<item_id>.jpg
 catalog truth: data/item_catalog_raw.json (121 items)
"""
from __future__ import annotations

import hashlib
import io
import json
import time
import urllib.request
from pathlib import Path

from PIL import Image

ROOT = Path(__file__).resolve().parents[3]
DATA = ROOT / "data"
ICONS = DATA / "equipment_icons"
INDEX = DATA / "equipment_icon_index.json"
ICON_URL = "https://game.gtimg.cn/images/yxzj/img201606/itemimg/{item_id}.jpg"
GRID = 16


def grid_of(im: Image.Image) -> list[int]:
    gray = im.convert("L").resize((GRID, GRID), Image.BILINEAR)
    return list(gray.getdata())


def norm(v: list[int]) -> list[float]:
    mean = sum(v) / len(v)
    var = sum((x - mean) ** 2 for x in v) / len(v)
    std = (var ** 0.5) or 1.0
    return [(x - mean) / std for x in v]


def main() -> None:
    ICONS.mkdir(parents=True, exist_ok=True)
    catalog = json.loads((DATA / "item_catalog_raw.json").read_text(encoding="utf-8"))
    entries = []
    missing = []
    for item in catalog["items"]:
        item_id = int(item["item_id"])
        name = item["item_name"]
        target = ICONS / f"{item_id}.jpg"
        data = None
        if target.exists() and target.stat().st_size > 200:
            data = target.read_bytes()
        else:
            req = urllib.request.Request(
                ICON_URL.format(item_id=item_id),
                headers={"User-Agent": "Mozilla/5.0", "Referer": "https://pvp.qq.com/"},
            )
            try:
                with urllib.request.urlopen(req, timeout=8) as resp:
                    data = resp.read()
                if len(data) > 200:
                    target.write_bytes(data)
            except Exception:
                missing.append({"item_id": item_id, "item_name": name})
                time.sleep(0.03)
                continue
        try:
            im = Image.open(io.BytesIO(data)).convert("RGB")
            g = grid_of(im)
            entries.append(
                {
                    "item_id": item_id,
                    "item_name": name,
                    "icon": f"equipment_icons/{item_id}.jpg",
                    "grid_sha256": hashlib.sha256(bytes(g)).hexdigest(),
                    "grid": g,
                    "norm": [round(x, 4) for x in norm(g)],
                }
            )
        except Exception:
            missing.append({"item_id": item_id, "item_name": name})

    payload = {
        "grid_size": GRID,
        "source_url": ICON_URL,
        "catalog_hash": catalog.get("content_hash"),
        "indexed_count": len(entries),
        "missing_count": len(missing),
        "entries": entries,
        "missing": missing,
    }
    INDEX.write_text(json.dumps(payload, ensure_ascii=False, separators=(",", ":")), encoding="utf-8")
    print(f"indexed={len(entries)} missing={len(missing)} indexKB={round(INDEX.stat().st_size/1024)}")
    if missing:
        print("missing sample:", missing[:8])


if __name__ == "__main__":
    main()
