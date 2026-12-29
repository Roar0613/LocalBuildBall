"""Full-frame automatic hero / equipment detector for the iOS TrollStore branch.

This is an explicit extension to the original project: the user's iPad client
uploads the captured frame and asks the server to detect both ally and enemy
heroes plus owned equipment without manual entry. The original privacy-preserving
endpoint (/api/frames/analyze, 16x16 grids only) is left untouched.

Detection is template matching on 16x16 luminance fingerprints (no black-box
model), so all matches remain explainable and debuggable. Coordinates and
thresholds require real iPad screenshot calibration.
"""
from __future__ import annotations

import io
import json
from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "data"
GRID = 16
PORTRAIT_INDEX = DATA / "portrait_index.json"
EQUIPMENT_INDEX = DATA / "equipment_icon_index.json"
PORTRAITS_DIR = DATA / "portraits"
EQUIPMENT_ICONS_DIR = DATA / "equipment_icons"


@dataclass(frozen=True)
class Template:
    kind: str  # "hero" | "item"
    key: int
    name: str
    vector: np.ndarray  # normalized 256-dim float32


@dataclass(frozen=True)
class Detection:
    kind: str
    key: int
    name: str
    score: float
    box: tuple[int, int, int, int]  # x, y, w, h in original frame coordinates


def _normalize(grid: list[int] | np.ndarray) -> np.ndarray:
    v = np.asarray(grid, dtype=np.float32).reshape(-1)
    mean = float(v.mean())
    std = float(v.std())
    if std < 1e-3:
        return np.zeros_like(v)
    return (v - mean) / std


def _grid_from_image(im: Image.Image) -> np.ndarray:
    return _normalize(np.asarray(im.convert("L").resize((GRID, GRID), Image.BILINEAR), dtype=np.float32))


def load_templates() -> list[Template]:
    templates: list[Template] = []

    portrait_meta = json.loads(PORTRAIT_INDEX.read_text(encoding="utf-8"))
    hero_names = {
        hero["ename"]: hero["cname"]
        for hero in json.loads((DATA / "hero_catalog_raw.json").read_text(encoding="utf-8"))["heroes"]
    }
    for entry in portrait_meta["entries"]:
        path = PORTRAITS_DIR / f"{entry['hero_id']}.jpg"
        if not path.exists():
            # Some index builds store portraits under the official ename filename.
            candidates = list(PORTRAITS_DIR.glob(f"*{entry['hero_id']}*"))
            if not candidates:
                continue
            path = candidates[0]
        vec = _grid_from_image(Image.open(path))
        name = hero_names.get(entry["hero_id"], entry.get("hero_name", ""))
        templates.append(Template("hero", entry["hero_id"], name, vec))

    if EQUIPMENT_INDEX.exists():
        equip_meta = json.loads(EQUIPMENT_INDEX.read_text(encoding="utf-8"))
        for entry in equip_meta["entries"]:
            path = EQUIPMENT_ICONS_DIR / f"{entry['item_id']}.jpg"
            if not path.exists():
                continue
            templates.append(Template("item", entry["item_id"], entry["item_name"], _grid_from_image(Image.open(path))))

    return templates


_CACHE: list[Template] | None = None


def get_templates() -> list[Template]:
    global _CACHE
    if _CACHE is None:
        _CACHE = load_templates()
    return _CACHE


def _window_grid(gray_small: np.ndarray, x: int, y: int, size: int) -> np.ndarray:
    patch = gray_small[y : y + size, x : x + size]
    im = Image.fromarray(patch.astype(np.uint8), mode="L").resize((GRID, GRID), Image.BILINEAR)
    return _normalize(np.asarray(im, dtype=np.float32))


def _scan_kind(
    gray_small: np.ndarray,
    scale_to_orig: float,
    templates: list[Template],
    kind: str,
    sizes: list[int],
    threshold: float,
    limit: int = 12,
) -> list[Detection]:
    if not templates:
        return []
    matrix = np.stack([t.vector for t in templates], axis=1)  # 256 x N
    h, w = gray_small.shape
    found: list[Detection] = []

    for size in sizes:
        stride = max(6, size // 3)
        for y in range(0, h - size + 1, stride):
            for x in range(0, w - size + 1, stride):
                vec = _window_grid(gray_small, x, y, size)
                corr = vec @ matrix / GRID  # cosine similarity in [-1, 1]
                idx = int(np.argmax(corr))
                score = float(corr[idx])
                if score < threshold:
                    continue
                t = templates[idx]
                bx = int(round(x * scale_to_orig))
                by = int(round(y * scale_to_orig))
                bw = int(round(size * scale_to_orig))
                found.append(Detection(t.kind, t.key, t.name, round(score, 4), (bx, by, bw, bw)))

    found.sort(key=lambda d: d.score, reverse=True)
    selected: list[Detection] = []
    per_key: dict[int, int] = {}
    for det in found:
        if det.kind != kind:
            continue
        # A hero/item can appear at most twice (one per team); cap duplicates.
        if per_key.get(det.key, 0) >= 2:
            continue
        x1, y1, w1, h1 = det.box
        cx, cy = x1 + w1 / 2, y1 + h1 / 2
        too_close = False
        for kept in selected:
            kx, ky, kw, kh = kept.box
            kcx, kcy = kx + kw / 2, ky + kh / 2
            if abs(cx - kcx) < 0.85 * min(w1, kw) and abs(cy - kcy) < 0.85 * min(h1, kh):
                too_close = True
                break
        if too_close:
            continue
        selected.append(det)
        per_key[det.key] = per_key.get(det.key, 0) + 1
        if len(selected) >= limit:
            break
    return selected


def _split_teams(heroes: list[Detection], width: int, height: int) -> tuple[list[Detection], list[Detection], str]:
    """Split detected heroes into (ally, enemy) using the axis with best separation.

    Horizontal split follows the original project's draft layout (allies left,
    enemies right); vertical split follows in-game HUD (enemies top, allies bottom).
    """
    if len(heroes) < 2:
        return heroes[:5], [], "single_cluster"

    xs = np.array([d.box[0] + d.box[2] / 2 for d in heroes], dtype=float)
    ys = np.array([d.box[1] + d.box[3] / 2 for d in heroes], dtype=float)

    def separation(vals: np.ndarray) -> float:
        ordered = np.sort(vals)
        cut = len(ordered) // 2
        left, right = ordered[:cut], ordered[cut:]
        spread = float(left.std() + right.std()) + 1.0
        return abs(float(right.mean() - left.mean())) / spread

    sep_x, sep_y = separation(xs), separation(ys)
    if sep_x >= sep_y and sep_x > 0.6:
        # Draft hero-select layout: allies on the left, enemies on the right.
        ally = [d for d in heroes if d.box[0] + d.box[2] / 2 < width / 2]
        enemy = [d for d in heroes if d.box[0] + d.box[2] / 2 >= width / 2]
        assumption = "horizontal_split_left_ally_right_enemy"
    elif sep_y > 0.6:
        # In-game HUD: enemy team bar at top, ally status at bottom.
        enemy = [d for d in heroes if d.box[1] + d.box[3] / 2 < height / 2]
        ally = [d for d in heroes if d.box[1] + d.box[3] / 2 >= height / 2]
        assumption = "vertical_split_top_enemy_bottom_ally"
    else:
        ranked = sorted(heroes, key=lambda d: d.score, reverse=True)
        enemy, ally = ranked[:5], ranked[5:]
        assumption = "confidence_rank_fallback"

    return ally[:5], enemy[:5], assumption


def _assign_items(items: list[Detection], ally: list[Detection], enemy: list[Detection], width: int, height: int):
    if not ally and not enemy:
        return [], []
    ally_centers = [(d.box[0] + d.box[2] / 2, d.box[1] + d.box[3] / 2) for d in ally]
    enemy_centers = [(d.box[0] + d.box[2] / 2, d.box[1] + d.box[3] / 2) for d in enemy]

    def nearest_dist(pt: tuple[float, float], centers: list[tuple[float, float]]) -> float:
        if not centers:
            return float("inf")
        return min(((pt[0] - c[0]) ** 2 + (pt[1] - c[1]) ** 2) ** 0.5 for c in centers)

    ally_items: list[Detection] = []
    enemy_items: list[Detection] = []
    for item in items:
        pt = (item.box[0] + item.box[2] / 2, item.box[1] + item.box[3] / 2)
        # Items sit in the HUD bar below/above their owner's portrait; x alignment is the strongest cue.
        if nearest_dist(pt, ally_centers) <= nearest_dist(pt, enemy_centers):
            ally_items.append(item)
        else:
            enemy_items.append(item)
    return ally_items, enemy_items


def analyze_full_frame(image_bytes: bytes, max_side: int = 1280) -> dict[str, object]:
    im = Image.open(io.BytesIO(image_bytes)).convert("RGB")
    orig_w, orig_h = im.size
    scale = min(1.0, max_side / max(orig_w, orig_h))
    small_w, small_h = max(1, int(orig_w * scale)), max(1, int(orig_h * scale))
    small = im.resize((small_w, small_h), Image.LANCZOS)
    gray = np.asarray(small.convert("L"), dtype=np.uint8)

    templates = get_templates()
    hero_templates = [t for t in templates if t.kind == "hero"]
    item_templates = [t for t in templates if t.kind == "item"]

    # Scale search windows relative to the working resolution.
    base = max(small_w, small_h)
    hero_sizes = sorted({max(16, int(round(base * r))) for r in (0.035, 0.055, 0.08, 0.11)})
    item_sizes = sorted({max(14, int(round(base * r))) for r in (0.025, 0.04, 0.06)})

    heroes = _scan_kind(gray, 1 / scale, hero_templates, "hero", hero_sizes, threshold=0.72, limit=10)
    items = _scan_kind(gray, 1 / scale, item_templates, "item", item_sizes, threshold=0.76, limit=14)
    ally, enemy, assumption = _split_teams(heroes, orig_w, orig_h)
    ally_items, enemy_items = _assign_items(items, ally, enemy, orig_w, orig_h)

    def as_dict(det: Detection) -> dict[str, object]:
        return {
            "kind": det.kind,
            "id": det.key,
            "name": det.name,
            "confidence": det.score,
            "box": list(det.box),
        }

    return {
        "frame": {"width": orig_w, "height": orig_h, "working_size": [small_w, small_h]},
        "layout_assumption": assumption,
        "ally_heroes": as_list(ally),
        "enemy_heroes": as_list(enemy),
        "ally_items": as_list(ally_items),
        "enemy_items": as_list(enemy_items),
        "detections": [as_dict(d) for d in heroes + items],
        "template_counts": {"heroes": len(hero_templates), "items": len(item_templates)},
    }


def as_list(dets: list[Detection]) -> list[dict[str, object]]:
    return [
        {"id": d.key, "name": d.name, "confidence": d.score, "box": list(d.box)}
        for d in dets
    ]
