"""Micro-benchmark del servicio PyCUDA aislado (sin backend ni Supabase).

Se ejecuta DENTRO del contenedor upsglam_pycuda (llama a http://localhost:8000/process):
    docker cp gpu_bench.py upsglam_pycuda:/tmp/ ; docker cp <foto_con_cara> upsglam_pycuda:/tmp/cara.png
    docker exec upsglam_pycuda python /tmp/gpu_bench.py /tmp/cara.png > results/gpu_bench.csv

A) Escalado: los 6 filtros con la misma foto reescalada a 4 anchos, 15 repeticiones c/u
   (más 2 de calentamiento descartadas). Mide gpu_time_ms (eventos CUDA) y service_ms.
B) Concurrencia: c clientes simultáneos (1..16) envían a la vez una imagen de 1024 px con
   "media"; muestra la cola FIFO (queue_wait_ms) y el rechazo 429 cuando hay > MAX_PENDING.
"""
import csv
import io
import json
import sys
import threading
import time
import urllib.error
import urllib.request
import uuid

from PIL import Image

URL = "http://localhost:8000/process"
FILTERS = [("media", {}), ("nitidez", {}), ("laplaciano", {}), ("perrito", {}), ("batalla", {}),
           ("don_bosco", {"escena": 1})]
WIDTHS = [256, 512, 1024, 2048]
REPS, WARM = 15, 2


def encode(img):
    b = io.BytesIO()
    img.save(b, "JPEG", quality=90)
    return b.getvalue()


def call(data, filt, params):
    rid = str(uuid.uuid4())
    bnd = "----bench" + rid[:8]
    parts = [f'--{bnd}\r\nContent-Disposition: form-data; name="filter"\r\n\r\n{filt}\r\n',
             f'--{bnd}\r\nContent-Disposition: form-data; name="params"\r\n\r\n{json.dumps(params)}\r\n',
             f'--{bnd}\r\nContent-Disposition: form-data; name="file"; filename="x.jpg"\r\nContent-Type: image/jpeg\r\n\r\n']
    body = "".join(parts).encode() + data + f"\r\n--{bnd}--\r\n".encode()
    req = urllib.request.Request(URL, body, {"Content-Type": f"multipart/form-data; boundary={bnd}", "X-Request-Id": rid})
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            status, js = r.status, json.load(r)
    except urllib.error.HTTPError as e:
        status, js = e.code, json.loads(e.read() or b"{}")
    return rid, status, (time.perf_counter() - t0) * 1000, js.get("metrics") or {}, js.get("error")


def main():
    src = Image.open(sys.argv[1]).convert("RGB")
    w = csv.writer(sys.stdout)
    w.writerow(["prueba", "request_id", "filtro", "ancho", "alto", "concurrencia", "status", "error",
                "cliente_ms", "service_ms", "queue_wait_ms", "gpu_time_ms", "total_threads", "grid", "block", "caras"])

    # A) escalado por resolución
    for width in WIDTHS:
        img = src.resize((width, round(src.height * width / src.width)), Image.LANCZOS)
        data = encode(img)
        for filt, params in FILTERS:
            for i in range(WARM + REPS):
                rid, st, ms, m, err = call(data, filt, params)
                if i < WARM:
                    continue
                w.writerow(["escalado", rid, filt, img.width, img.height, 1, st, err or "", round(ms, 3),
                            m.get("service_ms"), m.get("queue_wait_ms"), m.get("gpu_time_ms"), m.get("total_threads"),
                            m.get("grid_dim"), m.get("block_dim"), m.get("faces")])
            sys.stdout.flush()

    # B) concurrencia: c solicitudes disparadas a la vez (barrera), 3 rondas por nivel
    img = src.resize((1024, round(src.height * 1024 / src.width)), Image.LANCZOS)
    data = encode(img)
    for c in (1, 2, 4, 8, 16):
        for _ in range(3):
            rows, lock = [], threading.Lock()
            barrier = threading.Barrier(c)

            def worker():
                barrier.wait()
                r = call(data, "media", {})
                with lock:
                    rows.append(r)

            ts = [threading.Thread(target=worker) for _ in range(c)]
            for t in ts:
                t.start()
            for t in ts:
                t.join()
            for rid, st, ms, m, err in rows:
                w.writerow(["concurrencia", rid, "media", img.width, img.height, c, st, err or "", round(ms, 3),
                            m.get("service_ms"), m.get("queue_wait_ms"), m.get("gpu_time_ms"), m.get("total_threads"),
                            m.get("grid_dim"), m.get("block_dim"), m.get("faces")])
            time.sleep(0.5)


if __name__ == "__main__":
    main()
