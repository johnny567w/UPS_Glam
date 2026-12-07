"""Gráficas y tabla del micro-benchmark de la GPU (results/gpu_bench.csv)."""
import csv
import statistics as st
import sys
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

from analyze import C, INK2, style  # misma paleta y estilo

sys.stdout.reconfigure(encoding="utf-8")
res = Path(__file__).parent / "results"
rows = list(csv.DictReader(open(res / "gpu_bench.csv", encoding="utf-8")))
g = res / "graficas"
g.mkdir(exist_ok=True)
plt.rcParams.update({"font.size": 9, "font.family": "DejaVu Sans"})


def p95(v):
    s = sorted(v)
    return s[round(.95 * (len(s) - 1))]


esc = defaultdict(list)
for r in rows:
    if r["prueba"] == "escalado" and r["status"] == "200":
        esc[(r["filtro"], int(r["ancho"]), int(r["alto"]))].append(r)
filters = list(dict.fromkeys(k[0] for k in esc))
widths = sorted({k[1] for k in esc})

md = ["# Micro-benchmark del servicio PyCUDA (aislado)", "",
      "15 repeticiones por celda (2 de calentamiento descartadas). Tiempos en ms. "
      "*Kernel* = eventos CUDA; *servicio* = todo dentro de PyCUDA (decodificar, detectar caras, GPU, codificar PNG).", "",
      "| Filtro | Imagen | Hilos | Grid | Kernel mediana | Kernel P95 | Servicio mediana | % del servicio en GPU |",
      "|---|---|---:|---|---:|---:|---:|---:|"]
for (f, w, h), v in esc.items():
    k = [float(x["gpu_time_ms"]) for x in v]
    s = [float(x["service_ms"]) for x in v]
    md.append(f"| {f} | {w}×{h} | {int(v[0]['total_threads']):,} | {v[0]['grid']} | {st.median(k):.3f} | {p95(k):.3f} | "
              f"{st.median(s):.1f} | {st.median(k) / st.median(s) * 100:.1f} % |")

# 1. Tiempo de kernel vs resolución (una línea por filtro)
fig, ax = plt.subplots(figsize=(9, 4.4), dpi=150)
for i, f in enumerate(filters):
    xs = [w for w in widths if (f, w) in {(k[0], k[1]) for k in esc}]
    ys = [st.median(float(x["gpu_time_ms"]) for k, v in esc.items() if k[0] == f and k[1] == w for x in v) for w in xs]
    ax.plot(xs, ys, color=C[i], linewidth=2, marker="o", markersize=5, label=f)
ax.set_xticks(widths, [f"{w}px" for w in widths])
style(ax, "Tiempo de kernels CUDA según el ancho de la imagen (mediana)", "ms (eventos CUDA)")
ax.legend(frameon=False, ncol=3, loc="upper left")
fig.tight_layout()
fig.savefig(g / "5_gpu_kernel_vs_resolucion.png")
plt.close(fig)

# 2. Servicio completo: parte GPU vs resto (filtro media)
fig, ax = plt.subplots(figsize=(9, 4.2), dpi=150)
kern = [st.median(float(x["gpu_time_ms"]) for x in esc[k]) for k in esc if k[0] == "media"]
serv = [st.median(float(x["service_ms"]) for x in esc[k]) for k in esc if k[0] == "media"]
labs = [f"{k[1]}×{k[2]}" for k in esc if k[0] == "media"]
x = range(len(labs))
ax.bar(list(x), kern, .55, color=C[0], label="Kernels CUDA", edgecolor="white", linewidth=1)
ax.bar(list(x), [s - k for s, k in zip(serv, kern)], .55, bottom=kern, color=C[3],
       label="CPU: decodificar JPG + copias + codificar PNG", edgecolor="white", linewidth=1)
for i, (k, s) in enumerate(zip(kern, serv)):
    ax.text(i, s, f"GPU {k / s * 100:.1f} %", ha="center", va="bottom", fontsize=8, color=INK2)
ax.set_xticks(list(x), labs)
ax.margins(y=.1)
style(ax, "Filtro media: ¿cuánto del tiempo del servicio es GPU?", "ms (mediana)")
ax.legend(frameon=False, loc="upper left")
fig.tight_layout()
fig.savefig(g / "6_servicio_gpu_vs_cpu.png")
plt.close(fig)

# 3. Concurrencia: aceptadas vs 429 y latencia
con = defaultdict(list)
for r in rows:
    if r["prueba"] == "concurrencia":
        con[int(r["concurrencia"])].append(r)
cs = sorted(con)
md += ["", "## Concurrencia contra el servicio GPU (media, 1024 px, MAX_PENDING=4)", "",
       "| Clientes simultáneos | Solicitudes | Aceptadas | Rechazo 429 | Latencia cliente mediana | máx | Espera en cola mediana | máx |",
       "|---:|---:|---:|---:|---:|---:|---:|---:|"]
for c in cs:
    v = con[c]
    ok = [r for r in v if r["status"] == "200"]
    lat = [float(r["cliente_ms"]) for r in ok]
    qw = [float(r["queue_wait_ms"]) for r in ok]
    md.append(f"| {c} | {len(v)} | {len(ok)} | {len(v) - len(ok)} ({(len(v) - len(ok)) / len(v) * 100:.0f} %) | "
              f"{st.median(lat):.1f} | {max(lat):.1f} | {st.median(qw):.1f} | {max(qw):.1f} |")
fig, (a1, a2) = plt.subplots(1, 2, figsize=(10, 3.8), dpi=150)
okn = [sum(r["status"] == "200" for r in con[c]) for c in cs]
rej = [len(con[c]) - o for c, o in zip(cs, okn)]
xx = range(len(cs))
a1.bar(list(xx), okn, .55, color=C[0], label="Aceptadas (200)", edgecolor="white", linewidth=1)
a1.bar(list(xx), rej, .55, bottom=okn, color=C[1], label="Rechazadas (429)", edgecolor="white", linewidth=1)
a1.set_xticks(list(xx), [str(c) for c in cs])
a1.set_xlabel("clientes simultáneos (3 ráfagas)", color=INK2)
style(a1, "Política de admisión: cola de 4", "solicitudes")
a1.legend(frameon=False, loc="upper left")
med = [st.median(float(r["cliente_ms"]) for r in con[c] if r["status"] == "200") for c in cs]
a2.plot(list(xx), med, color=C[0], linewidth=2, marker="o", markersize=5)
a2.set_xticks(list(xx), [str(c) for c in cs])
a2.set_xlabel("clientes simultáneos", color=INK2)
a2.set_ylim(0, max(med) * 1.2)
style(a2, "Latencia de las aceptadas (mediana)", "ms")
fig.tight_layout()
fig.savefig(g / "7_concurrencia_gpu.png")
plt.close(fig)

(res / "gpu_bench.md").write_text("\n".join(md) + "\n", encoding="utf-8")
print("\n".join(md))
