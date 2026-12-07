"""Demo en vivo (~10 s): concurrencia contra el servicio GPU, sin backend ni Supabase.

Dispara a la vez 1, 4 y 8 solicitudes del filtro "media" (1024 px) y muestra en una tabla
el tiempo de GPU (eventos CUDA), la espera en la cola FIFO y los rechazos 429 cuando se
supera MAX_PENDING. No guarda nada en la base ni en Storage.

Uso (PowerShell, desde la carpeta load-tests, con `docker compose up -d`):
    docker cp demo_cola.py upsglam_pycuda:/tmp/
    docker exec upsglam_pycuda python /tmp/demo_cola.py
"""
import io
import json
import threading
import time
import urllib.error
import urllib.request
import uuid

from PIL import Image

URL = "http://localhost:8000/process"


def jpeg_1024():
    img = Image.radial_gradient("L").resize((1024, 768)).convert("RGB")
    b = io.BytesIO()
    img.save(b, "JPEG", quality=90)
    return b.getvalue()


def call(data):
    rid = str(uuid.uuid4())
    bnd = "----demo" + rid[:8]
    head = (f'--{bnd}\r\nContent-Disposition: form-data; name="filter"\r\n\r\nmedia\r\n'
            f'--{bnd}\r\nContent-Disposition: form-data; name="file"; filename="x.jpg"\r\n'
            f'Content-Type: image/jpeg\r\n\r\n').encode()
    body = head + data + f"\r\n--{bnd}--\r\n".encode()
    req = urllib.request.Request(URL, body, {"Content-Type": f"multipart/form-data; boundary={bnd}",
                                             "X-Request-Id": rid})
    t0 = time.perf_counter()
    try:
        with urllib.request.urlopen(req, timeout=60) as r:
            status, js = r.status, json.load(r)
    except urllib.error.HTTPError as e:
        status, js = e.code, json.loads(e.read() or b"{}")
    ms = (time.perf_counter() - t0) * 1000
    err = js.get("error")
    code = err.get("code") if isinstance(err, dict) else err
    return rid, status, ms, js.get("metrics") or {}, code


def ronda(data, c):
    rows, lock, barrier = [], threading.Lock(), threading.Barrier(c)

    def worker():
        barrier.wait()
        r = call(data)
        with lock:
            rows.append(r)

    ts = [threading.Thread(target=worker) for _ in range(c)]
    for t in ts:
        t.start()
    for t in ts:
        t.join()
    return rows


def main():
    data = jpeg_1024()
    call(data)  # calentamiento
    print("Filtro media, imagen 1024x768, solicitudes simultaneas contra el servicio GPU\n")
    for c in (1, 4, 8):
        rows = ronda(data, c)
        ok = [r for r in rows if r[1] == 200]
        print(f"=== {c} a la vez: {len(ok)} aceptadas, {c - len(ok)} rechazadas (429)")
        print(f"{'job id':10} {'HTTP':>4} {'cliente ms':>10} {'cola ms':>8} {'GPU ms':>7}  grid / block / hilos")
        for rid, st, ms, m, code in sorted(rows, key=lambda r: r[2]):
            if st == 200:
                print(f"{rid[:8]:10} {st:>4} {ms:>10.1f} {m.get('queue_wait_ms', 0):>8.1f} "
                      f"{m.get('gpu_time_ms', 0):>7.2f}  {m.get('grid_dim')} / {m.get('block_dim')} / "
                      f"{m.get('total_threads')}")
            else:
                print(f"{rid[:8]:10} {st:>4} {ms:>10.1f}  {code}")
        print()
        time.sleep(1)


if __name__ == "__main__":
    main()
