"""Dibuja el diagrama entidad-relación de MODELO_DATOS.md como imagen (docs/img/modelo_er.png).

Uso:  load-tests/.venv/Scripts/python docs/make_er.py
"""
from pathlib import Path

import matplotlib
matplotlib.use("Agg")
import matplotlib.pyplot as plt
from matplotlib.patches import FancyBboxPatch

LH = 0.36          # alto de línea
W = 3.9            # ancho de caja
HEAD = "#257de0"

E = {
    "auth.users": (0.0, 0.0, ["id  PK", "email"]),
    "follows": (0.0, -3.2, ["follower_id  PK, FK", "following_id  PK, FK", "created_at"]),
    "filters": (0.0, -7.4, ["id  PK", "name  UK", "display_name", "description", "classification",
                             "params_schema  jsonb", "enabled"]),
    "profiles": (5.8, 0.0, ["id  PK, FK → auth.users", "username  UK", "display_name", "avatar_url",
                             "bio  (≤ 150)", "created_at"]),
    "processing_jobs": (5.8, -4.5, ["id  PK  (= X-Request-Id)", "user_id  FK", "filter_id  FK", "params  jsonb",
                                     "original_path", "result_path", "status", "error", "width, height",
                                     "block_dim  int[3]", "grid_dim  int[3]", "total_threads", "gpu_time_ms",
                                     "created_at, completed_at"]),
    "comments": (11.4, 1.4, ["id  PK", "post_id  FK", "user_id  FK", "content  (1..500)", "created_at"]),
    "likes": (11.4, -8.6, ["id  PK", "post_id  FK", "user_id  FK", "created_at", "UK (post_id, user_id)"]),
    "posts": (16.8, -3.4, ["id  PK", "user_id  FK", "job_id  FK, UK", "caption  (≤ 2200)",
                            "created_at", "updated_at"]),
}

def box(name):
    x, y, attrs = E[name]
    h = (len(attrs) + 1) * LH + 0.2
    return x, y - h, W, h  # x0, y0 (abajo), ancho, alto

fig, ax = plt.subplots(figsize=(17, 10))
ax.set_aspect("equal")
ax.axis("off")

def anchor(name, side, frac=0.5):
    x0, y0, w, h = box(name)
    return {"l": (x0, y0 + h * frac), "r": (x0 + w, y0 + h * frac),
            "t": (x0 + w * frac, y0 + h), "b": (x0 + w * frac, y0)}[side]

# (origen, lado, frac, destino, lado, frac, card_origen, card_destino, etiqueta)
R = [
    ("auth.users", "r", .5, "profiles", "l", .78, "1", "1", "trigger"),
    ("profiles", "l", .45, "follows", "r", .85, "1", "N", "sigue"),
    ("profiles", "l", .1, "follows", "r", .2, "1", "N", "es seguido"),
    ("filters", "r", .5, "processing_jobs", "l", .2, "1", "N", "se aplica en"),
    ("profiles", "b", .5, "processing_jobs", "t", .5, "1", "N", "solicita"),
    ("processing_jobs", "r", .55, "posts", "l", .35, "1", "0..1", "se publica como"),
    ("profiles", "r", .75, "comments", "l", .4, "1", "N", "escribe"),
    ("profiles", "r", .45, "posts", "l", .8, "1", "N", "publica"),
    ("profiles", "r", .2, "likes", "l", .6, "1", "N", "da"),
    ("posts", "t", .5, "comments", "r", .4, "1", "N", "tiene"),
    ("posts", "b", .5, "likes", "r", .5, "1", "N", "recibe"),
]

for a, sa, fa, b, sb, fb, ca, cb, lab in R:
    (x1, y1), (x2, y2) = anchor(a, sa, fa), anchor(b, sb, fb)
    ax.plot([x1, x2], [y1, y2], color="#6b7280", lw=1.1, zorder=1)
    for (px, py), (qx, qy), c in (((x1, y1), (x2, y2), ca), ((x2, y2), (x1, y1), cb)):
        L = max(((qx - px) ** 2 + (qy - py) ** 2) ** 0.5, 1e-6)
        t = min(0.5, 0.25 * L) / L
        ax.text(px + (qx - px) * t, py + (qy - py) * t + 0.12, c, fontsize=8.5, fontweight="bold",
                color="#374151", ha="center", va="bottom", zorder=3)
    ax.text((x1 + x2) / 2, (y1 + y2) / 2, lab, fontsize=8, style="italic", color="#374151",
            ha="center", va="center", zorder=3,
            bbox=dict(boxstyle="round,pad=0.15", fc="white", ec="none"))

for name, (x, y, attrs) in E.items():
    x0, y0, w, h = box(name)
    ax.add_patch(FancyBboxPatch((x0, y0), w, h, boxstyle="round,pad=0,rounding_size=0.08",
                                fc="white", ec="#374151", lw=1.1, zorder=2))
    ax.add_patch(FancyBboxPatch((x0, y0 + h - LH - 0.1), w, LH + 0.1, boxstyle="square,pad=0",
                                fc=HEAD, ec="#374151", lw=1.1, zorder=2))
    ax.text(x0 + w / 2, y0 + h - (LH + 0.1) / 2, name, color="white", fontsize=10,
            fontweight="bold", ha="center", va="center", zorder=3)
    for i, at in enumerate(attrs):
        ax.text(x0 + 0.12, y0 + h - LH - 0.1 - (i + 0.6) * LH, at, fontsize=8.3,
                family="monospace", va="center", zorder=3, color="#111827")

ax.set_xlim(-0.3, 21.0)
ax.set_ylim(-12.8, 1.8)
out = Path(__file__).parent / "img" / "modelo_er.png"
out.parent.mkdir(exist_ok=True)
fig.savefig(out, dpi=170, bbox_inches="tight", facecolor="white")
print(out)
