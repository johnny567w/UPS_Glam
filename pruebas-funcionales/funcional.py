"""UPSGlam · matriz de validación funcional automatizada (escenarios 2, 4, 5, 6, 7 y 8 del plan).

El escenario 1 (filtros) son las pruebas unitarias de pycuda-service/tests (pytest) y el 3 (flujo
desde la APK) se demuestra en vivo con la APK. Este script cubre el resto contra el backend
real (WebFlux + Supabase + PyCUDA) y guarda TODA la evidencia (peticiones, respuestas y logs).

Requiere dos cuentas de UPSGlam (A y B) para los escenarios multiusuario y de permisos:
    UPS_EMAIL_A / UPS_PASSWORD_A / UPS_EMAIL_B / UPS_PASSWORD_B   (variables de entorno)
Ejecutar con run_funcional.ps1, que pide las contraseñas sin guardarlas.

Deja limpias las publicaciones y comentarios que crea (los borra al final, lo que a su vez
prueba DELETE). Los jobs procesados quedan en el historial, como en uso normal.
"""
import io
import json
import os
import random
import subprocess
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
# 127.0.0.1 y no "localhost": en Windows Python prueba primero IPv6 (::1) y pierde ~2 s por petición.
BASE = os.environ.get("BASE_URL", "http://127.0.0.1:8080")
OUT = Path(__file__).parent / "resultados"
OUT.mkdir(exist_ok=True)
IMG = ROOT / "load-tests" / "img"
FACE = ROOT / "don_bosco_filtro" / "don_bosco_bebe_filtro.png"

evidence = []   # cada petición/respuesta
results = []    # filas de la matriz
sys.stdout.reconfigure(encoding="utf-8")


# ---------------- HTTP ----------------
def req(method, path, token=None, body=None, files=None, label="", url=None):
    url = url or BASE + path
    headers = {}
    data = None
    if token:
        headers["Authorization"] = f"Bearer {token}"
    if files is not None:
        bnd = "----upsglam" + uuid.uuid4().hex[:12]
        buf = io.BytesIO()
        for name, val in files.items():
            buf.write(f"--{bnd}\r\n".encode())
            if isinstance(val, tuple):
                fname, content, ctype = val
                buf.write(f'Content-Disposition: form-data; name="{name}"; filename="{fname}"\r\nContent-Type: {ctype}\r\n\r\n'.encode())
                buf.write(content)
            else:
                buf.write(f'Content-Disposition: form-data; name="{name}"\r\n\r\n{val}'.encode())
            buf.write(b"\r\n")
        buf.write(f"--{bnd}--\r\n".encode())
        data = buf.getvalue()
        headers["Content-Type"] = f"multipart/form-data; boundary={bnd}"
    elif body is not None:
        data = json.dumps(body).encode()
        headers["Content-Type"] = "application/json"
    r = urllib.request.Request(url, data=data, method=method, headers=headers)
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(r, timeout=120) as resp:
            status, raw = resp.status, resp.read()
    except urllib.error.HTTPError as e:
        status, raw = e.code, e.read()
    ms = round((time.perf_counter() - t0) * 1000, 1)
    try:
        js = json.loads(raw) if raw else None
    except ValueError:
        js = None
    shown = js if js is not None else f"<{len(raw)} bytes>"
    if label != "login":  # nunca se guardan tokens
        evidence.append({"label": label, "method": method, "path": path if not url else url[:120],
                         "status": status, "ms": ms, "response": redact(shown)})
    return status, js, raw


def redact(x):
    if isinstance(x, dict):
        return {k: ("<oculto>" if "token" in k else redact(v)) for k, v in x.items()}
    if isinstance(x, list):
        return [redact(v) for v in x[:5]]
    return x


def login(which):
    s, js, _ = req("POST", "/api/auth/login", body={"email": os.environ[f"UPS_EMAIL_{which}"],
                                                     "password": os.environ[f"UPS_PASSWORD_{which}"]}, label="login")
    if s != 200:
        sys.exit(f"No se pudo iniciar sesión con la cuenta {which}: {s} {js}")
    return js["access_token"], js["user"]["id"]


def record(n, nombre, entrada, pasos, esperado, obtenido, ok, evid=""):
    results.append({"escenario": n, "caso": nombre, "entrada": entrada, "pasos": pasos, "esperado": esperado,
                    "obtenido": obtenido, "ok": bool(ok), "evidencia": evid})
    print(f"[{'OK' if ok else 'FALLA'}] E{n} {nombre}: {obtenido}")


def png_size(raw):
    if len(raw) < 24 or raw[1:4] != b"PNG":
        return None
    return int.from_bytes(raw[16:20], "big"), int.from_bytes(raw[20:24], "big")


def gpu_logs(since, ids):
    out = subprocess.run(["docker", "logs", "--since", since, "upsglam_pycuda"], capture_output=True, text=True,
                         encoding="utf-8", errors="replace")
    lines = (out.stdout + out.stderr).splitlines()
    return {i: [l for l in lines if i in l] for i in ids}


def img(i):
    return (IMG / f"vu_{i:02d}.jpg").read_bytes(), 240 + i, 180 + i


def job(token, data, filt, params=None, name="foto.jpg", ctype="image/jpeg", label=""):
    files = {"file": (name, data, ctype), "filter": filt}
    if params is not None:
        files["params"] = json.dumps(params)
    return req("POST", "/api/jobs", token, files=files, label=label)


# ---------------- SSE ----------------
class SSE(threading.Thread):
    def __init__(self, token):
        super().__init__(daemon=True)
        self.token, self.events, self.ready = token, [], threading.Event()

    def run(self):
        r = urllib.request.Request(BASE + "/api/events", headers={"Authorization": f"Bearer {self.token}",
                                                                 "Accept": "text/event-stream"})
        try:
            with urllib.request.urlopen(r, timeout=300) as resp:
                self.ready.set()
                for line in resp:
                    line = line.decode("utf-8", "replace").strip()
                    if line.startswith("data:"):
                        try:
                            ev = json.loads(line[5:])
                            ev["_recibido"] = datetime.now(timezone.utc).isoformat()
                            self.events.append(ev)
                        except ValueError:
                            pass
        except Exception as e:  # noqa: BLE001
            self.events.append({"type": "_error", "detail": str(e)})
            self.ready.set()

    def wait_for(self, pred, timeout=10):
        end = time.time() + timeout
        while time.time() < end:
            for e in self.events:
                if pred(e):
                    return e
            time.sleep(0.1)
        return None


# ---------------- escenarios ----------------
def main():
    since = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    ta, ua = login("A")
    tb, ub = login("B")
    s, h, _ = req("GET", "/api/health", label="health")
    print("health:", s, h)

    # ---- E2 + E7: uso real de GPU, métricas persistidas vs log del servicio ----
    data, w, hh = img(3)
    s, ja, _ = job(ta, data, "media", label="E2 job media")
    ok = s == 201 and ja.get("status") == "COMPLETED"
    s2, jb, _ = req("GET", f"/api/jobs/{ja['id']}", ta, label="E7 historial job") if ok else (0, {}, b"")
    time.sleep(1)
    logs = gpu_logs(since, [ja.get("id", "-")])[ja.get("id", "-")] if ok else []
    gpu_line = next((l for l in logs if "COMPLETED metrics=" in l), "")
    gpu_m = json.loads(gpu_line.split("metrics=", 1)[1]) if gpu_line else {}
    record(2, "Uso real de GPU trazado por request_id",
           f"vu_03.jpg ({w}×{hh}), filtro media",
           "POST /api/jobs → buscar job.id en los logs de upsglam_pycuda",
           "El log del servicio PyCUDA muestra el mismo id con métricas de eventos CUDA",
           f"{len(logs)} líneas con job={ja.get('id', '?')[:8]}…; gpu_time_ms={gpu_m.get('gpu_time_ms')}, "
           f"kernels={[k.get('kernel') for k in gpu_m.get('kernels', [])]}",
           bool(gpu_line) and gpu_m.get("gpu_time_ms") is not None, "\n".join(logs))
    keys = ["width", "height", "block_dim", "grid_dim", "total_threads", "gpu_time_ms"]
    same = ok and all(jb.get(k) == gpu_m.get(k) for k in keys)
    record(7, "Métricas persistidas = métricas del servicio GPU",
           f"job {ja.get('id', '?')}", "GET /api/jobs/{id} (fila de processing_jobs) vs log del servicio GPU",
           "width, height, block_dim, grid_dim, total_threads y gpu_time_ms idénticos",
           "BD: " + json.dumps({k: jb.get(k) for k in keys}) + " | GPU: " + json.dumps({k: gpu_m.get(k) for k in keys}),
           same)
    first_job = ja

    # ---- E4: aislamiento multiusuario (simultáneo) ----
    res = {}

    def run(who, token, i, filt):
        d, ww, hhh = img(i)
        st, js, _ = job(token, d, filt, label=f"E4 job {who}")
        size = None
        if st == 201:
            _, _, raw = req("GET", "", url=js["result_url"], label=f"E4 descarga {who}")
            size = png_size(raw)
        res[who] = (st, js, (ww, hhh), size)

    for ronda in range(3):
        ia, ib = 10 + ronda, 30 + ronda
        th = [threading.Thread(target=run, args=("A", ta, ia, "laplaciano")),
              threading.Thread(target=run, args=("B", tb, ib, "nitidez"))]
        for t in th:
            t.start()
        for t in th:
            t.join()
        (sa, ja4, ea, za), (sb, jb4, eb, zb) = res["A"], res["B"]
        ok = (sa == 201 and sb == 201 and za == ea and zb == eb and ja4["user_id"] == ua and jb4["user_id"] == ub
              and f"/{ua}/" in ja4["result_url"] and f"/{ub}/" in jb4["result_url"])
        # B no puede ver el job de A
        s_cross, _, _ = req("GET", f"/api/jobs/{ja4['id']}", tb, label="E4 B consulta job de A") if sa == 201 else (0, 0, 0)
        record(4, f"Aislamiento multiusuario (ronda {ronda + 1})",
               f"A: vu_{ia}.jpg {ea[0]}×{ea[1]} laplaciano | B: vu_{ib}.jpg {eb[0]}×{eb[1]} nitidez, enviados a la vez",
               "2 hilos POST /api/jobs simultáneos → descargar cada PNG → comparar tamaño y dueño; B pide el job de A",
               "Cada uno recibe SU resultado (tamaño y carpeta de su user_id); B no puede leer el job de A (404)",
               f"A {sa} PNG {za} · B {sb} PNG {zb} · B→job de A: {s_cross}",
               ok and s_cross == 404)

    # ---- E5: entradas inválidas ----
    fake = b"esto es un archivo de texto renombrado a png\n" * 20
    s, js, _ = job(ta, fake, "media", name="falso.png", ctype="image/png", label="E5 txt renombrado")
    record(5, "Archivo falso (.txt renombrado a .png)", "falso.png con contenido de texto", "POST /api/jobs",
           "400 INVALID_IMAGE (se valida la cabecera real, no la extensión)", f"{s} {js and js.get('error')}",
           s == 400 and js and js.get("error") == "INVALID_IMAGE")
    big = os.urandom(11 * 1024 * 1024)
    s, js, _ = job(ta, b"\x89PNG\r\n\x1a\n" + big, "media", name="grande.png", ctype="image/png", label="E5 11 MB")
    record(5, "Archivo que excede el límite de peso", "PNG de 11 MB (límite 10 MB)", "POST /api/jobs",
           "413 FILE_TOO_LARGE", f"{s} {js and js.get('error')}", s == 413)
    data, _, _ = img(5)
    s, js, _ = job(ta, data, "filtro_que_no_existe", label="E5 filtro inexistente")
    record(5, "Filtro inexistente", "filter=filtro_que_no_existe", "POST /api/jobs", "422 INVALID_FILTER",
           f"{s} {js and js.get('error')}", s == 422 and js and js.get("error") == "INVALID_FILTER")
    s, js, _ = job(ta, data, "media", {"radius": 99}, label="E5 parámetro fuera de rango")
    record(5, "Parámetro fuera de rango", "media con radius=99 (rango 1–7)", "POST /api/jobs", "422 INVALID_PARAMS",
           f"{s} {js and js.get('error')}: {js and js.get('detail')}", s == 422 and js and js.get("error") == "INVALID_PARAMS")
    s, js, _ = req("GET", "/api/jobs", None, label="E5 sin token")
    record(5, "Ruta protegida sin JWT", "GET /api/jobs sin Authorization", "GET /api/jobs", "401", str(s), s == 401)

    # ---- E8: recuperación ante fallos ----
    s1, j1, _ = job(ta, fake, "media", name="falso.png", ctype="image/png", label="E8 fallo provocado")
    s2, j2, _ = job(ta, data, "media", label="E8 solicitud válida posterior")
    s3, hist, _ = req("GET", "/api/jobs?limit=20", ta, label="E8 historial")
    completed_after = s2 == 201 and j2.get("status") == "COMPLETED"
    failed_as_ok = any(r.get("status") == "COMPLETED" and r.get("error") for r in (hist or []))
    record(8, "Error controlado y luego solicitud válida",
           "1) archivo corrupto 2) vu_05.jpg válida", "POST inválido → POST válido → GET /api/jobs",
           "El fallo NO se guarda como COMPLETED; la siguiente válida se procesa normal",
           f"fallo: {s1} {j1 and j1.get('error')} · válida: {s2} {j2 and j2.get('status')} · "
           f"jobs COMPLETED con error: {int(failed_as_ok)}", s1 == 400 and completed_after and not failed_as_ok)
    # Fallo dentro de la GPU (pasa validación del backend, falla en el servicio) → se registra FAILED
    s4, j4, _ = job(ta, data, "perrito", label="E8 sin cara (falla en servicio GPU)")
    time.sleep(0.5)
    s5, hist2, _ = req("GET", "/api/jobs?limit=5", ta, label="E8 historial tras NO_FACE")
    failed_row = next((r for r in (hist2 or []) if r.get("status") == "FAILED" and "NO_FACE" in str(r.get("error"))), None)
    s6, j6, _ = job(ta, data, "nitidez", label="E8 válida tras fallo GPU")
    record(8, "Fallo dentro del servicio GPU y recuperación",
           "perrito sobre imagen SIN cara, luego nitidez válida", "POST → GET /api/jobs → POST",
           "422 NO_FACE, fila FAILED con métricas en null; la siguiente se completa",
           f"{s4} {j4 and j4.get('error')} · fila FAILED: {bool(failed_row)} "
           f"(gpu_time_ms={failed_row and failed_row.get('gpu_time_ms')}) · siguiente: {s6} {j6 and j6.get('status')}",
           s4 == 422 and failed_row is not None and failed_row.get("gpu_time_ms") is None and s6 == 201)

    # ---- E6: permisos y tiempo real entre dos sesiones ----
    sse_a = SSE(ta)
    sse_a.start()
    sse_a.ready.wait(10)
    s, post, _ = req("POST", "/api/posts", ta, body={"jobId": first_job["id"], "caption": "Prueba funcional E6"},
                     label="E6 A publica")
    pid = post and post.get("id")
    s_upd, ju, _ = req("PUT", f"/api/posts/{pid}", tb, body={"caption": "hackeado por B"}, label="E6 B edita post de A")
    s_del, jd, _ = req("DELETE", f"/api/posts/{pid}", tb, label="E6 B borra post de A")
    s_chk, jchk, _ = req("GET", f"/api/posts/{pid}", ta, label="E6 A verifica su post")
    intact = s_chk == 200 and jchk.get("caption") == "Prueba funcional E6"
    record(6, "Permisos: B no puede editar ni borrar la publicación de A",
           "post de A", "B: PUT y DELETE /api/posts/{id} → A: GET", "403/404 para B y la publicación intacta",
           f"PUT {s_upd} {ju and ju.get('error')} · DELETE {s_del} {jd and jd.get('error')} · caption intacto: {intact}",
           s_upd in (403, 404) and s_del in (403, 404) and intact)
    # Latencia de tiempo real = desde que B recibe la respuesta hasta que A recibe el evento SSE
    # (negativa si el evento llega antes que la propia respuesta HTTP).
    s_like, jl, _ = req("POST", f"/api/posts/{pid}/like", tb, label="E6 B da like")
    t0 = datetime.now(timezone.utc)
    ev_like = sse_a.wait_for(lambda e: e.get("type") == "like" and e.get("post_id") == pid)
    lat_like = ev_like and round((datetime.fromisoformat(ev_like["_recibido"]) - t0).total_seconds() * 1000)
    s_com, jc, _ = req("POST", f"/api/posts/{pid}/comments", tb, body={"content": "¡Qué buen filtro! 👏 (E6)"},
                       label="E6 B comenta")
    t0 = datetime.now(timezone.utc)
    ev_com = sse_a.wait_for(lambda e: e.get("type") == "comment_created" and e.get("post_id") == pid)
    lat_com = ev_com and round((datetime.fromisoformat(ev_com["_recibido"]) - t0).total_seconds() * 1000)
    record(6, "Tiempo real: A ve el like y el comentario de B sin recargar",
           "A conectado a GET /api/events (SSE); B da like y comenta", "B: POST like / POST comentario → A recibe eventos",
           "A recibe 'like' y 'comment_created' por SSE",
           f"like {s_like} → evento {lat_like} ms tras la respuesta ({ev_like and ev_like.get('like_count')} likes) · "
           f"comentario {s_com} → evento {lat_com} ms tras la respuesta", s_like == 200 and ev_like and s_com == 201 and ev_com,
           json.dumps([ev_like, ev_com], ensure_ascii=False))
    s_dc, _, _ = req("DELETE", f"/api/comments/{jc and jc.get('id')}", ta, label="E6 A (dueño del post) intenta borrar comentario de B")
    s_dc_b, _, _ = req("DELETE", f"/api/comments/{jc and jc.get('id')}", tb, label="E6 B borra su comentario")
    record(6, "Borrado de comentarios", "comentario de B en post de A", "A intenta borrar → B borra el suyo",
           "Solo el autor del comentario puede borrarlo", f"A: {s_dc} · B: {s_dc_b}", s_dc in (403, 404) and s_dc_b in (200, 204))
    s_own, _, _ = req("PUT", f"/api/posts/{pid}", ta, body={"caption": "Editado por su dueño"}, label="E6 A edita su post")
    ev_upd = sse_a.wait_for(lambda e: e.get("type") == "post_updated" and e.get("post_id") == pid)
    s_owndel, _, _ = req("DELETE", f"/api/posts/{pid}", ta, label="E6 A borra su post")
    ev_del = sse_a.wait_for(lambda e: e.get("type") == "post_deleted" and e.get("post_id") == pid)
    record(6, "El dueño sí puede editar y borrar", "post de A", "A: PUT y DELETE /api/posts/{id}",
           "200/204 y eventos post_updated / post_deleted", f"PUT {s_own} · DELETE {s_owndel} · eventos: "
           f"{bool(ev_upd)}/{bool(ev_del)}", s_own == 200 and s_owndel in (200, 204) and ev_upd and ev_del)

    # ---- guardar evidencia ----
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    (OUT / f"evidencia_{stamp}.json").write_text(json.dumps({"resultados": results, "peticiones": evidence,
                                                             "eventos_sse_A": sse_a.events}, indent=2,
                                                            ensure_ascii=False, default=str), encoding="utf-8")
    md = ["| # | Caso | Entrada | Pasos | Esperado | Obtenido | Resultado |", "|---|---|---|---|---|---|---|"]
    for r in results:
        cell = lambda t: str(t).replace("|", "\\|").replace("\n", " ")  # noqa: E731
        md.append(f"| E{r['escenario']} | {cell(r['caso'])} | {cell(r['entrada'])} | {cell(r['pasos'])} | "
                  f"{cell(r['esperado'])} | {cell(r['obtenido'])} | {'✅' if r['ok'] else '❌'} |")
    (OUT / f"matriz_{stamp}.md").write_text("\n".join(md) + "\n", encoding="utf-8")
    print(f"\n{sum(r['ok'] for r in results)}/{len(results)} casos OK → {OUT}")


if __name__ == "__main__":
    random.seed(1)
    main()
