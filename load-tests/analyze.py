"""Analiza la salida CSV de k6 y genera tablas + gráficas para el informe.

Uso:  .venv\\Scripts\\python analyze.py results\\k6.csv
Salida en results/: resumen.md, resumen.json y graficas/*.png
"""
import csv
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

import matplotlib

matplotlib.use("Agg")
import matplotlib.pyplot as plt  # noqa: E402

ORDER = ["calentamiento", "carga_baja", "carga_media", "carga_alta", "repeticion_media",
         "estres_12", "estres_16", "estres_24", "estres_32", "recuperacion"]
VUS = {"calentamiento": 1, "carga_baja": 2, "carga_media": 4, "carga_alta": 8, "repeticion_media": 4,
       "estres_12": 12, "estres_16": 16, "estres_24": 24, "estres_32": 32, "recuperacion": 2}
LABEL = {"calentamiento": "Calent.\n1 VU", "carga_baja": "Baja\n2", "carga_media": "Media\n4",
         "carga_alta": "Alta\n8", "repeticion_media": "Rep.\nmedia 4", "estres_12": "Estrés\n12",
         "estres_16": "Estrés\n16", "estres_24": "Estrés\n24", "estres_32": "Estrés\n32",
         "recuperacion": "Recup.\n2"}
TRENDS = ["e2e_ms", "post_ms", "download_ms", "queue_wait_ms", "gpu_kernel_ms", "gpu_service_ms",
          "gpu_call_ms", "storage_ms", "db_ms"]
RATES = ["rechazo_429", "errores_otros", "integridad_ok"]

# Paleta categórica de referencia (modo claro), en orden fijo.
C = ["#257de0", "#f47230", "#00b894", "#f2a600", "#ee7fac", "#008a17", "#6a4ce2", "#ec4647"]
INK, INK2, GRID = "#191919", "#666666", "#e6e6e6"


def pct(v, p):
    if not v:
        return None
    s = sorted(v)
    k = (len(s) - 1) * p
    f = int(k)
    return s[f] + (s[min(f + 1, len(s) - 1)] - s[f]) * (k - f)


def load(path):
    trends = defaultdict(lambda: defaultdict(list))
    rates = defaultdict(lambda: defaultdict(list))
    span = defaultdict(lambda: [float("inf"), 0.0])
    points = []  # (t, e2e, escenario)
    with open(path, newline="", encoding="utf-8") as fh:
        for row in csv.DictReader(fh):
            sc, name = row.get("scenario") or "", row["metric_name"]
            if sc not in VUS:
                continue
            t, v = float(row["timestamp"]), float(row["metric_value"])
            span[sc][0] = min(span[sc][0], t)
            span[sc][1] = max(span[sc][1], t)
            if name in TRENDS:
                trends[sc][name].append(v)
                if name == "e2e_ms":
                    points.append((t, v, sc))
            elif name in RATES:
                rates[sc][name].append(v)
    return trends, rates, span, points


def summarize(trends, rates, span, slot):
    out = {}
    for sc in ORDER:
        if sc not in span:
            continue
        dur = 20 if sc.startswith(("calentamiento", "estres")) else slot
        d = {"vus": VUS[sc], "duracion_s": dur}
        for m in TRENDS:
            v = trends[sc][m]
            d[m] = {"n": len(v), "med": pct(v, .5), "p95": pct(v, .95), "avg": statistics.fmean(v) if v else None,
                    "max": max(v) if v else None}
        for m in RATES:
            v = rates[sc][m]
            d[m] = sum(v) / len(v) if v else None
        n_ok = len(trends[sc]["e2e_ms"])
        n_total = len(rates[sc]["rechazo_429"])
        d["solicitudes"] = n_total
        d["completados"] = n_ok
        d["throughput_rps"] = n_ok / dur
        d["intentos_rps"] = n_total / dur
        out[sc] = d
    return out


def degradation(s):
    """Punto de degradación: primer escalón con p95 e2e > 3x el p95 de carga baja, o > 50 % de rechazo."""
    base = s.get("carga_baja", {}).get("e2e_ms", {}).get("p95")
    for sc in [x for x in ORDER if x.startswith("estres") or x == "carga_alta"]:
        if sc not in s:
            continue
        p95 = s[sc]["e2e_ms"]["p95"]
        rej = s[sc]["rechazo_429"] or 0
        if (base and p95 and p95 > 3 * base) or rej > .5:
            return sc, base
    return None, base


def f(x, nd=1):
    return "—" if x is None else f"{x:,.{nd}f}"


def write_md(s, deg, base, outdir):
    L = ["# Resultados de la prueba de carga (k6)", "",
         "Tiempos en milisegundos. *e2e* = POST /api/jobs + descarga del PNG desde Supabase Storage.", "",
         "## Latencia y rendimiento por nivel", "",
         "| Nivel | VUs | Solicitudes | Completados | Throughput (img/s) | e2e mediana | e2e P95 | POST P95 | Rechazo 429 | Otros errores | Integridad |",
         "|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|"]
    for sc, d in s.items():
        L.append(f"| {sc} | {d['vus']} | {d['solicitudes']} | {d['completados']} | {f(d['throughput_rps'], 2)} | "
                 f"{f(d['e2e_ms']['med'])} | {f(d['e2e_ms']['p95'])} | {f(d['post_ms']['p95'])} | "
                 f"{f((d['rechazo_429'] or 0) * 100)} % | {f((d['errores_otros'] or 0) * 100)} % | "
                 f"{'—' if d['integridad_ok'] is None else f(d['integridad_ok'] * 100) + ' %'} |")
    L += ["", "## Desglose por etapa (medianas)", "",
          "| Nivel | Cola GPU | Kernels CUDA | Servicio GPU | Llamada backend→GPU | Storage | BD | Descarga cliente |",
          "|---|---:|---:|---:|---:|---:|---:|---:|"]
    for sc, d in s.items():
        L.append(f"| {sc} | {f(d['queue_wait_ms']['med'], 2)} | {f(d['gpu_kernel_ms']['med'], 2)} | "
                 f"{f(d['gpu_service_ms']['med'])} | {f(d['gpu_call_ms']['med'])} | {f(d['storage_ms']['med'])} | "
                 f"{f(d['db_ms']['med'])} | {f(d['download_ms']['med'])} |")
    L += ["", "## Desglose por etapa (P95)", "",
          "| Nivel | Cola GPU | Kernels CUDA | Servicio GPU | Llamada backend→GPU | Storage | BD | Descarga cliente |",
          "|---|---:|---:|---:|---:|---:|---:|---:|"]
    for sc, d in s.items():
        L.append(f"| {sc} | {f(d['queue_wait_ms']['p95'], 2)} | {f(d['gpu_kernel_ms']['p95'], 2)} | "
                 f"{f(d['gpu_service_ms']['p95'])} | {f(d['gpu_call_ms']['p95'])} | {f(d['storage_ms']['p95'])} | "
                 f"{f(d['db_ms']['p95'])} | {f(d['download_ms']['p95'])} |")
    a, b = s.get("carga_media"), s.get("repeticion_media")
    if a and b and a["e2e_ms"]["med"] and b["e2e_ms"]["med"]:
        diff = (b["e2e_ms"]["med"] - a["e2e_ms"]["med"]) / a["e2e_ms"]["med"] * 100
        L += ["", f"**Repetibilidad:** la mediana e2e de la repetición (4 VUs) difiere {diff:+.1f} % de la carga media original."]
    L += ["", f"**Punto de degradación** (criterio: P95 e2e > 3 × P95 de carga baja = {f(base and 3 * base)} ms, "
              f"o rechazo > 50 %): **{deg or 'no alcanzado'}**."]
    (outdir / "resumen.md").write_text("\n".join(L) + "\n", encoding="utf-8")


def style(ax, title, ylabel):
    ax.set_title(title, loc="left", fontsize=12, color=INK, pad=12)
    ax.set_ylabel(ylabel, color=INK2)
    ax.grid(axis="y", color=GRID, linewidth=.8)
    ax.set_axisbelow(True)
    for sp in ("top", "right", "left"):
        ax.spines[sp].set_visible(False)
    ax.spines["bottom"].set_color("#bbbbbb")
    ax.tick_params(colors=INK2, length=0)


def plots(s, points, outdir):
    g = outdir / "graficas"
    g.mkdir(exist_ok=True)
    keys = list(s)
    x = range(len(keys))
    labels = [LABEL[k] for k in keys]
    plt.rcParams.update({"font.size": 9, "font.family": "DejaVu Sans"})

    # 1. Latencia e2e: mediana vs P95
    fig, ax = plt.subplots(figsize=(10, 4.2), dpi=150)
    w = .38
    med = [s[k]["e2e_ms"]["med"] or 0 for k in keys]
    p95 = [s[k]["e2e_ms"]["p95"] or 0 for k in keys]
    ax.bar([i - w / 2 - .01 for i in x], med, w, color=C[0], label="Mediana")
    ax.bar([i + w / 2 + .01 for i in x], p95, w, color=C[1], label="P95")
    for i, v in zip(x, p95):
        ax.text(i + w / 2, v, f"{v:,.0f}", ha="center", va="bottom", fontsize=7, color=INK2)
    ax.set_xticks(list(x), labels)
    style(ax, "Latencia extremo a extremo (subir foto → resultado descargable)", "ms")
    ax.legend(frameon=False, loc="upper left", bbox_to_anchor=(0, 1.02), ncol=2)
    ax.margins(y=.12)
    fig.tight_layout()
    fig.savefig(g / "1_latencia_e2e.png")
    plt.close(fig)

    # 2. Throughput y rechazo (dos gráficos, un eje cada uno)
    fig, (a1, a2) = plt.subplots(2, 1, figsize=(10, 5.6), dpi=150, sharex=True)
    thr = [s[k]["throughput_rps"] for k in keys]
    a1.bar(list(x), thr, .6, color=C[0])
    for i, v in zip(x, thr):
        a1.text(i, v, f"{v:.2f}", ha="center", va="bottom", fontsize=7, color=INK2)
    style(a1, "Throughput: imágenes completadas por segundo", "img/s")
    rej = [(s[k]["rechazo_429"] or 0) * 100 for k in keys]
    err = [(s[k]["errores_otros"] or 0) * 100 for k in keys]
    a2.bar([i - .2 for i in x], rej, .38, color=C[2], label="Rechazo 429 (cola llena)")
    a2.bar([i + .2 for i in x], err, .38, color=C[7], label="Otros errores")
    style(a2, "Tasa de rechazo y de error", "% de solicitudes")
    a2.set_ylim(0, max(5, max(rej + err) * 1.15))
    a2.legend(frameon=False, loc="upper left")
    a2.set_xticks(list(x), labels)
    fig.tight_layout()
    fig.savefig(g / "2_throughput_rechazo.png")
    plt.close(fig)

    # 3. Desglose por etapa (medianas apiladas)
    segs = [("Cola GPU", lambda d: d["queue_wait_ms"]["med"]),
            ("Servicio GPU (decodif. + kernels + PNG)", lambda d: (d["gpu_service_ms"]["med"] or 0) - (d["queue_wait_ms"]["med"] or 0)),
            ("Red interna backend↔GPU", lambda d: (d["gpu_call_ms"]["med"] or 0) - (d["gpu_service_ms"]["med"] or 0)),
            ("Subida a Storage", lambda d: d["storage_ms"]["med"]),
            ("INSERT en BD", lambda d: d["db_ms"]["med"]),
            ("Otras consultas a Supabase (filtro + URL firmada)",
             lambda d: (d["post_ms"]["med"] or 0) - sum((d[m]["med"] or 0) for m in ("gpu_call_ms", "storage_ms", "db_ms"))),
            ("Descarga del resultado", lambda d: d["download_ms"]["med"])]
    fig, ax = plt.subplots(figsize=(10, 5.2), dpi=150)
    bottom = [0.0] * len(keys)
    for j, (name, fn) in enumerate(segs):
        vals = [max(fn(s[k]) or 0, 0) for k in keys]
        ax.bar(list(x), vals, .6, bottom=bottom, color=C[j], label=name, edgecolor="white", linewidth=1)
        bottom = [b + v for b, v in zip(bottom, vals)]
    ax.set_xticks(list(x), labels)
    style(ax, "¿Dónde se va el tiempo? Mediana de cada etapa (POST + descarga)", "ms")
    ax.legend(frameon=False, fontsize=8, loc="upper center", bbox_to_anchor=(.5, -.16), ncol=3)
    fig.tight_layout()
    fig.savefig(g / "3_desglose_etapas.png")
    plt.close(fig)

    # 4. Línea de tiempo de la prueba
    if points:
        t0 = min(p[0] for p in points)
        fig, ax = plt.subplots(figsize=(10, 4), dpi=150)
        ax.scatter([p[0] - t0 for p in points], [p[1] for p in points], s=6, color=C[0], alpha=.45, linewidths=0)
        for k in keys:
            ts = [p[0] - t0 for p in points if p[2] == k]
            if ts:
                ax.axvspan(min(ts), max(ts), color="#f3f3f3" if keys.index(k) % 2 else "#fafafa", zorder=0)
                ax.text((min(ts) + max(ts)) / 2, 1.0, LABEL[k].replace("\n", " "), transform=ax.get_xaxis_transform(),
                        ha="center", va="bottom", fontsize=6.5, color=INK2)
        style(ax, "Latencia e2e de cada solicitud completada a lo largo de la prueba", "ms")
        ax.set_title(ax.get_title(), loc="left", pad=22)
        ax.set_xlabel("segundos desde el inicio", color=INK2)
        fig.tight_layout()
        fig.savefig(g / "4_linea_tiempo.png")
        plt.close(fig)


def main():
    sys.stdout.reconfigure(encoding="utf-8")
    path = Path(sys.argv[1] if len(sys.argv) > 1 else "results/k6.csv")
    slot = int(sys.argv[2]) if len(sys.argv) > 2 else 45
    outdir = path.parent
    trends, rates, span, points = load(path)
    s = summarize(trends, rates, span, slot)
    deg, base = degradation(s)
    (outdir / "resumen.json").write_text(json.dumps({"niveles": s, "degradacion": deg}, indent=2, ensure_ascii=False), encoding="utf-8")
    write_md(s, deg, base, outdir)
    plots(s, points, outdir)
    print((outdir / "resumen.md").read_text(encoding="utf-8"))


if __name__ == "__main__":
    main()
