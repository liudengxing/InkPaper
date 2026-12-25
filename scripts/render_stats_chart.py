#!/usr/bin/env python3
"""InkPaper anonymous analytics chart renderer.

Reads the newest docs/云开发/匿名统计/data/stats-YYYY-MM-DD.json written by the
daily WorkBuddy task and renders a 1600x1000 PNG:

  - KPI cards: cumulative installs, latest-day installs, latest-day DAU
  - left panel : grouped bars for daily new installs vs DAU
  - right panel: cumulative installs line

Usage:
    python scripts/render_stats_chart.py
    python scripts/render_stats_chart.py --data-dir <dir> --out <png>

Only Pillow is required (the bundled DSH python has it; matplotlib is absent).
"""
from __future__ import annotations

import argparse
import datetime as dt
import functools
import json
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

# --------------------------------------------------------------------------- #
# palette / layout
# --------------------------------------------------------------------------- #
BG = (246, 242, 234)        # warm paper
CARD = (255, 253, 249)
BORDER = (231, 223, 210)
GRID = (236, 229, 217)
INK = (28, 38, 50)
INK_SOFT = (70, 82, 96)
MUTED = (122, 129, 138)
BLUE = (45, 74, 107)        # new installs
BLUE_TEXT = (40, 66, 96)
TERRA = (201, 124, 93)      # DAU
TERRA_TEXT = (158, 86, 58)
TEAL = (47, 111, 107)       # cumulative
TEAL_TEXT = (34, 84, 80)
GREEN = (61, 107, 82)

W, H = 1600, 1000
S = 2                       # supersample, then downscale for smooth edges
M = 72                      # page margin

WEEKDAYS = "一二三四五六日"


def _font_path(bold: bool) -> str:
    candidates = (
        [r"C:\Windows\Fonts\msyhbd.ttc", r"C:\Windows\Fonts\msyh.ttc"]
        if bold
        else [r"C:\Windows\Fonts\msyh.ttc", r"C:\Windows\Fonts\msyhbd.ttc"]
    )
    for p in candidates:
        if Path(p).exists():
            return p
    raise SystemExit("No Chinese font found (need msyh.ttc / msyhbd.ttc)")


@functools.lru_cache(maxsize=64)
def font(size: int, bold: bool = False) -> ImageFont.FreeTypeFont:
    return ImageFont.truetype(_font_path(bold), int(size * S))


def tint(color, bg, t):
    return tuple(int(round(color[i] * (1 - t) + bg[i] * t)) for i in range(3))


# --------------------------------------------------------------------------- #
# data loading
# --------------------------------------------------------------------------- #
def load_latest(data_dir: Path):
    files = sorted(data_dir.glob("stats-*.json"))
    if not files:
        raise SystemExit(f"No stats-*.json under {data_dir}")
    data = json.loads(files[-1].read_text(encoding="utf-8"))
    q = data["queries"]
    rows = []
    for r in q["F"]["rows"]:
        rows.append(
            {
                "date": str(r["d"])[:10],
                "installs": int(r["installs"]),
                "dau": int(r["dau"]),
                "cumulative": int(r["cumulative_installs"]),
            }
        )
    # Only days with activity are drawn (earlier zero days would flatten the chart).
    rows = [r for r in rows if r["installs"] > 0 or r["dau"] > 0]
    if not rows:
        raise SystemExit("No non-zero days in the latest trend query")

    c = q.get("C", {}).get("rows", [])
    g = q.get("G", {}).get("rows", [])
    platforms = sorted({str(r.get("platform", "")) for r in c if r.get("platform")})
    versions = sorted({str(r.get("app_version", "")) for r in g if r.get("app_version")})
    return data, rows, platforms, versions


# --------------------------------------------------------------------------- #
# rendering
# --------------------------------------------------------------------------- #
def render(data, rows, platforms, versions, out_path: Path):
    img = Image.new("RGB", (W * S, H * S), BG)
    draw = ImageDraw.Draw(img)

    def rr(x0, y0, x1, y1, radius, fill, outline=None, width=0):
        draw.rounded_rectangle(
            [x0 * S, y0 * S, x1 * S, y1 * S],
            radius=radius * S,
            fill=fill,
            outline=outline,
            width=int(width * S),
        )

    def rect(x0, y0, x1, y1, fill):
        draw.rectangle([x0 * S, y0 * S, x1 * S, y1 * S], fill=fill)

    def line(points, fill, width, joint=None):
        draw.line(
            [(x * S, y * S) for x, y in points],
            fill=fill,
            width=int(width * S),
            joint=joint,
        )

    def ell(cx, cy, rx, ry, fill, outline=None, width=0):
        draw.ellipse(
            [(cx - rx) * S, (cy - ry) * S, (cx + rx) * S, (cy + ry) * S],
            fill=fill,
            outline=outline,
            width=int(width * S),
        )

    def txt(x, y, s, size, fill, bold=False, anchor="la"):
        draw.text((x * S, y * S), s, font=font(size, bold), fill=fill, anchor=anchor)

    def tlen(s, size, bold=False):
        return draw.textlength(s, font=font(size, bold)) / S

    def day_label(ds):
        d = dt.date.fromisoformat(ds)
        return f"{d.month:02d}-{d.day:02d} 周{WEEKDAYS[d.weekday()]}"

    def short(ds):
        d = dt.date.fromisoformat(ds)
        return f"{d.month:02d}-{d.day:02d}"

    first, last = rows[0]["date"], rows[-1]["date"]
    last_short, prev_short = short(last), short(rows[-2]["date"]) if len(rows) > 1 else ""

    # ---------------- header ------------------------------------------------
    txt(M, 48, "INKPAPER  ·  匿名统计", 20, MUTED, bold=True)
    txt(M, 84, "每日安装与活跃趋势", 56, INK, bold=True)

    plat_txt = " / ".join(platforms) if platforms else "—"
    ver_txt = " / ".join(versions) if versions else "—"
    subtitle = f"{first} — {last}  ·  按 Asia/Shanghai 归日  ·  全部为 {plat_txt} / {ver_txt}"
    txt(M, 164, subtitle, 22, INK_SOFT)

    pill_w = tlen(f"数据截至 {last}", 21, True) + 48
    rr(W - M - pill_w, 84, W - M, 132, 24, CARD, BORDER, 1)
    txt(W - M - pill_w / 2, 107, f"数据截至 {last}", 21, INK_SOFT, bold=True, anchor="mm")

    # ---------------- KPI cards --------------------------------------------
    kpi_y, kpi_h, gap = 212, 140, 20
    kpi_w = (W - 2 * M - 2 * gap) / 3
    prev = rows[-2] if len(rows) > 1 else None
    latest = rows[-1]

    def delta_text(cur, before, pct=True):
        if before is None:
            return ""
        delta = cur - before
        sign = "+" if delta >= 0 else ""
        s = f"较前日 {sign}{delta}"
        if pct and before > 0:
            p = delta / before * 100
            s += f" · {p:+.0f}%"
        return s

    cards = [
        (TEAL, f"累计安装（截至 {last_short}）", str(latest["cumulative"]),
         delta_text(latest["cumulative"], prev["cumulative"] if prev else None)),
        (BLUE, f"{last_short} 新增安装", str(latest["installs"]),
         delta_text(latest["installs"], prev["installs"] if prev else None)),
        (TERRA, f"{last_short} DAU", str(latest["dau"]),
         delta_text(latest["dau"], prev["dau"] if prev else None)),
    ]
    for i, (dot_color, label, number, delta) in enumerate(cards):
        x0 = M + i * (kpi_w + gap)
        x1 = x0 + kpi_w
        rr(x0, kpi_y, x1, kpi_y + kpi_h, 22, CARD, BORDER, 1)
        ell(x0 + 36, kpi_y + 31, 5, 5, dot_color)
        txt(x0 + 50, kpi_y + 20, label, 20, INK_SOFT)
        txt(x0 + 30, kpi_y + 44, number, 58, INK, bold=True)
        if delta:
            txt(x1 - 28, kpi_y + 84, delta, 20, GREEN, bold=True, anchor="ra")

    # ---------------- panels ------------------------------------------------
    py, ph = 380, 540
    left_x, left_w = M, 832
    right_x, right_w = 928, 600

    for x0, w in ((left_x, left_w), (right_x, right_w)):
        rr(x0, py, x0 + w, py + ph, 24, CARD, BORDER, 1)

    plot_top = py + 122
    plot_bottom = py + ph - 80
    plot_h = plot_bottom - plot_top

    n = len(rows)
    xs = list(range(n))

    # ---- left panel: grouped bars -----------------------------------------
    lx = left_x
    txt(lx + 32, py + 24, "每日新增安装与 DAU", 26, INK, bold=True)

    legend_right = lx + left_w - 32
    legend_yc = py + 42
    for color, label in ((TERRA, "DAU"), (BLUE, "新增安装")):
        tw = tlen(label, 20, True)
        txt(legend_right, legend_yc, label, 20, INK_SOFT, bold=True, anchor="rm")
        ell(legend_right - tw - 15, legend_yc, 5, 5, color)
        legend_right -= tw + 15 + 5 + 24

    l_plot_left = lx + 86
    l_plot_right = lx + left_w - 36
    ymax = 20
    while ymax < max(max(r["installs"], r["dau"]) for r in rows):
        ymax += 10

    for tick in range(0, ymax + 1, 5):
        ty = plot_bottom - tick / ymax * plot_h
        line([(l_plot_left, ty), (l_plot_right, ty)], GRID, 1)
        txt(l_plot_left - 14, ty, str(tick), 19, MUTED, anchor="rm")

    group_w = (l_plot_right - l_plot_left) / n
    # Keep the pair of bars inside its group as the number of days grows.
    bar_gap = 10 if group_w >= 150 else 8
    pair_w = min(182.0, group_w * 0.78)
    bar_w = (pair_w - bar_gap) / 2
    lbl_size = 20 if n <= 5 else 18

    for i, r in enumerate(rows):
        cx = l_plot_left + (i + 0.5) * group_w
        for j, (val, color, tcolor) in enumerate(
            (
                (r["installs"], BLUE, BLUE_TEXT),
                (r["dau"], TERRA, TERRA_TEXT),
            )
        ):
            bx0 = cx - pair_w / 2 + j * (bar_w + bar_gap)
            bx1 = bx0 + bar_w
            height = val / ymax * plot_h
            by = plot_bottom - height
            if height < 14:
                rr(bx0, by, bx1, plot_bottom, 9, color)
            else:
                rr(bx0, by, bx1, plot_bottom, 10, color)
                rect(bx0, plot_bottom - 14, bx1, plot_bottom, color)
            txt((bx0 + bx1) / 2, by - 10, str(val), 22, tcolor, bold=True, anchor="ms")
        txt(cx, plot_bottom + 20, day_label(r["date"]), lbl_size, INK_SOFT, anchor="ma")

    # ---- right panel: cumulative line -------------------------------------
    rx = right_x
    txt(rx + 32, py + 24, "累计安装", 26, INK, bold=True)
    txt(rx + right_w - 32, py + 38, f"截至 {last_short}", 19, MUTED, anchor="ra")

    r_plot_left = rx + 86
    r_plot_right = rx + right_w - 36
    rymax = 40
    while rymax < max(r["cumulative"] for r in rows):
        rymax += 10

    for tick in range(0, rymax + 1, 10):
        ty = plot_bottom - tick / rymax * plot_h
        line([(r_plot_left, ty), (r_plot_right, ty)], GRID, 1)
        txt(r_plot_left - 14, ty, str(tick), 19, MUTED, anchor="rm")

    rgw = (r_plot_right - r_plot_left) / n
    # On the narrower panel drop the weekday once there are 5+ days.
    r_lbl = day_label if n <= 4 else short
    pts = []
    for i, r in enumerate(rows):
        cx = r_plot_left + (i + 0.5) * rgw
        cy = plot_bottom - r["cumulative"] / rymax * plot_h
        pts.append((cx, cy, r))

    if len(pts) > 1:
        fill_pts = [(pts[0][0], plot_bottom)] + [(x, y) for x, y, _ in pts] + [(pts[-1][0], plot_bottom)]
        draw.polygon([(x * S, y * S) for x, y in fill_pts], fill=tint(TEAL, CARD, 0.84))

    line([(x, y) for x, y, _ in pts], TEAL, 5, joint="curve")
    for x, y, r in pts:
        ell(x, y, 11, 11, TEAL)
        ell(x, y, 4.5, 4.5, CARD)
        txt(x, y - 22, str(r["cumulative"]), 24, TEAL_TEXT, bold=True, anchor="ms")
        txt(x, plot_bottom + 20, r_lbl(r["date"]), 19, INK_SOFT, anchor="ma")

    # ---------------- footer ------------------------------------------------
    note = "数据源：CloudBase 匿名统计（Asia/Shanghai 归日）"
    txt(M, 948, note, 18, MUTED)
    stamp = dt.datetime.now().strftime("%Y-%m-%d %H:%M")
    txt(W - M, 948, f"生成于 {stamp}", 18, MUTED, anchor="ra")

    final = img.resize((W, H), Image.LANCZOS)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    final.save(out_path)
    return out_path


def main():
    repo = Path(__file__).resolve().parent.parent
    default_data = repo / "docs" / "云开发" / "匿名统计" / "data"
    default_out = repo / "docs" / "云开发" / "匿名统计" / "charts" / "stats-latest.png"

    ap = argparse.ArgumentParser(description="Render InkPaper anonymous analytics chart")
    ap.add_argument("--data-dir", type=Path, default=default_data)
    ap.add_argument("--out", type=Path, default=default_out)
    args = ap.parse_args()

    data, rows, platforms, versions = load_latest(args.data_dir)
    out = render(data, rows, platforms, versions, args.out)
    print(f"wrote {out} ({len(rows)} days: {rows[0]['date']} .. {rows[-1]['date']})")


if __name__ == "__main__":
    main()
