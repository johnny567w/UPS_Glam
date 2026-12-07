"""Ejecución en GPU.

Política de concurrencia: PyCUDA liga el contexto CUDA al hilo que lo crea, así que
TODO el trabajo CUDA corre en UN solo hilo dedicado (worker). Las solicitudes entran
a una cola FIFO; si en ejecución + cola ya hay MAX_PENDING, se rechaza (429).
No existe fallback a CPU: si CUDA no está disponible se devuelve error explícito (503).
"""
import os
import queue
import threading
import time
from concurrent.futures import Future

import numpy as np
from PIL import Image

from . import config
from .kernels import KERNEL_SOURCE

KERNEL_NAMES = ("media", "nitidez", "laplaciano", "blit_rgba", "grade_game", "region_sum", "face_paste")
SPRITES = {
    "dog": "dog_filter.png",
    "hud_health": "hud_health.png", "hud_map": "hud_map.png", "hud_ammo": "hud_ammo.png",
    "hud_crosshair": "hud_crosshair.png", "hud_banner": "hud_banner.png",
    "hud_logo": "hud_logo.png",  # logo de fondo negro convertido a RGBA con assets/make_logo.py
}
# Sprite del perrito (422x750): centro de la nariz y ancho de las orejas, en píxeles del PNG.
DOG_NOSE = (240.0, 383.0)
DOG_EARS_WIDTH_PX = 322.0
DOG_EAR_SPAN = 1.1  # las orejas abarcan 1.1 veces el ancho de la cara
# Plantillas Don Bosco: elipse de la cabeza del bebé (cx, cy, rx, ry), zona de piel de referencia
# (para igualar el tono de la cara pegada) y si la escena es sepia.
TEMPLATES = {
    1: {"file": "don_bosco_1.png", "ellipse": (713.0, 776.0, 130.0, 142.0), "skin_box": (480, 300, 700, 520), "sepia": True},
    2: {"file": "don_bosco_2.png", "ellipse": (330.0, 618.0, 76.0, 88.0), "skin_box": (300, 590, 380, 650), "sepia": False},
}


class CudaUnavailable(RuntimeError):
    pass


class QueueFull(RuntimeError):
    pass


class CudaFailure(RuntimeError):
    def __init__(self, msg, metrics=None):
        super().__init__(msg)
        self.metrics = metrics


class GpuWorker:
    def __init__(self):
        self._q: "queue.Queue" = queue.Queue()
        self._pending = 0
        self._lock = threading.Lock()
        self._ready = threading.Event()
        self._init_error = None
        self.device_info = None
        self._thread = threading.Thread(target=self._run, name="cuda-worker", daemon=True)

    def start(self):
        self._thread.start()
        self._ready.wait()

    @property
    def available(self):
        return self._init_error is None

    @property
    def init_error(self):
        return self._init_error

    @property
    def pending(self):
        return self._pending

    def _load_assets(self, drv):
        """Recursos gráficos (Pillow solo los lee) subidos UNA vez a memoria de la GPU."""
        def up(arr):
            arr = np.ascontiguousarray(arr, dtype=np.uint8)
            d = drv.mem_alloc(arr.nbytes)
            drv.memcpy_htod(d, arr)
            return d
        self._sprites = {}
        for key, file in SPRITES.items():
            a = np.asarray(Image.open(os.path.join(config.ASSETS_DIR, file)).convert("RGBA"))
            self._sprites[key] = {"d": up(a), "w": a.shape[1], "h": a.shape[0]}
        self._templates = {}
        for scene, t in TEMPLATES.items():
            a = np.asarray(Image.open(os.path.join(config.ASSETS_DIR, t["file"])).convert("RGB"))
            x0, y0, x1, y1 = t["skin_box"]
            skin = a[y0:y1, x0:x1].reshape(-1, 3).mean(0).astype(np.float32)
            self._templates[scene] = {"d": up(a), "shape": a.shape, "ellipse": t["ellipse"],
                                      "skin": skin, "sepia": t["sepia"]}

    def call(self, fn):
        """Pruebas unitarias: ejecuta fn(worker) en el hilo dueño del contexto CUDA."""
        fut: Future = Future()
        with self._lock:
            self._pending += 1
        self._q.put((fut, "__call__", fn, None, [], time.perf_counter()))
        return fut.result()

    def submit(self, name, rgb, params, faces=()) -> Future:
        if not self.available:
            raise CudaUnavailable(self._init_error)
        with self._lock:
            if self._pending >= config.MAX_PENDING:
                raise QueueFull(f"Capacidad máxima alcanzada ({config.MAX_PENDING} solicitudes)")
            self._pending += 1
        fut: Future = Future()
        self._q.put((fut, name, rgb, params, list(faces), time.perf_counter()))
        return fut

    # ---- hilo CUDA ----
    def _run(self):
        try:
            import pycuda.driver as drv
            from pycuda.compiler import SourceModule

            drv.init()
            dev = drv.Device(0)
            ctx = dev.make_context()
            mod = SourceModule(KERNEL_SOURCE, no_extern_c=True, options=config.NVCC_OPTIONS)
            self._kernels = {n: mod.get_function(n) for n in KERNEL_NAMES}
            self._load_assets(drv)
            self.device_info = {
                "name": dev.name(),
                "compute_capability": "%d.%d" % dev.compute_capability(),
                "total_memory_mb": dev.total_memory() // (1024 * 1024),
                "driver_version": drv.get_driver_version(),
            }
        except Exception as e:  # noqa: BLE001
            self._init_error = f"CUDA no disponible: {type(e).__name__}: {e}"
            self._ready.set()
            return
        self._drv = drv
        self._ready.set()
        try:
            while True:
                fut, name, rgb, params, faces, queued_at = self._q.get()
                wait_ms = round((time.perf_counter() - queued_at) * 1000, 3)
                try:
                    if name == "__call__":  # solo pruebas: ejecuta una función dentro del hilo CUDA
                        fut.set_result(rgb(self))
                    else:
                        out, met = self._process(name, rgb, params, faces)
                        met["queue_wait_ms"] = wait_ms  # tiempo esperando en la cola FIFO
                        fut.set_result((out, met))
                except BaseException as e:  # noqa: BLE001
                    fut.set_exception(e)
                finally:
                    with self._lock:
                        self._pending -= 1
        finally:
            ctx.pop()

    def _process(self, name, rgb: np.ndarray, params: dict, faces):
        drv = self._drv
        h, w, _ = rgb.shape
        block = (config.BLOCK_X, config.BLOCK_Y, 1)
        out_h, out_w = (self._templates[params["escena"]]["shape"][:2] if name == "don_bosco" else (h, w))
        grid = _grid(out_w, out_h, block)
        metrics = {
            "filter": name, "width": out_w, "height": out_h,
            "input_width": w, "input_height": h,
            "block_dim": list(block), "grid_dim": list(grid),
            "total_threads": None, "gpu_time_ms": None,
            "faces": len(faces), "kernels": [],
        }
        arr = np.ascontiguousarray(rgb, dtype=np.uint8)
        d_in = d_out = None
        launches = []
        try:
            d_in = drv.mem_alloc(arr.nbytes)
            d_out = drv.mem_alloc(out_w * out_h * 3)
            drv.memcpy_htod(d_in, arr)
            start, end = drv.Event(), drv.Event()
            start.record()
            if name in ("media", "nitidez", "laplaciano"):
                extra = {"media": lambda: np.int32(params["radius"]),
                         "nitidez": lambda: np.float32(params["amount"]),
                         "laplaciano": lambda: np.float32(params["gain"])}[name]()
                self._launch(launches, name, grid, d_in, d_out, np.int32(w), np.int32(h), extra)
            elif name == "perrito":
                self._perrito(launches, d_in, d_out, w, h, params, faces)
            elif name == "batalla":
                self._batalla(launches, d_in, d_out, w, h, params, faces)
            elif name == "don_bosco":
                self._don_bosco(launches, d_in, d_out, w, h, params, faces)
            else:
                raise ValueError(f"Filtro sin implementación GPU: {name}")
            end.record()
            end.synchronize()
            metrics["gpu_time_ms"] = round(start.time_till(end), 4)
            metrics["kernels"] = launches
            metrics["total_threads"] = sum(k["threads"] for k in launches)
            out = np.empty((out_h, out_w, 3), np.uint8)
            drv.memcpy_dtoh(out, d_out)
            return out, metrics
        except Exception as e:  # noqa: BLE001
            # Memoria insuficiente u otro error CUDA: se reporta, nunca se recurre a CPU.
            if metrics["gpu_time_ms"] is None:
                if launches:
                    metrics["total_threads"] = sum(k["threads"] for k in launches)
                    metrics["kernels"] = launches
                if d_in is None or d_out is None:
                    metrics["block_dim"] = metrics["grid_dim"] = None
            raise CudaFailure(f"{type(e).__name__}: {e}", metrics) from e
        finally:
            for d in (d_in, d_out):
                if d is not None:
                    d.free()

    # ---------- utilidades de lanzamiento ----------
    def _launch(self, launches, kernel, grid, *args):
        block = (config.BLOCK_X, config.BLOCK_Y, 1)
        self._kernels[kernel](*args, block=block, grid=grid)
        launches.append({"kernel": kernel, "grid": list(grid),
                         "threads": block[0] * block[1] * grid[0] * grid[1] * grid[2]})

    def _blit(self, launches, d_img, w, h, sprite, x0, y0, dw, dh, opacity=1.0):
        dw, dh = int(round(dw)), int(round(dh))
        if dw < 2 or dh < 2:
            return
        block = (config.BLOCK_X, config.BLOCK_Y, 1)
        self._launch(launches, "blit_rgba", _grid(dw, dh, block), d_img, np.int32(w), np.int32(h),
                     sprite["d"], np.int32(sprite["w"]), np.int32(sprite["h"]),
                     np.int32(int(round(x0))), np.int32(int(round(y0))), np.int32(dw), np.int32(dh),
                     np.float32(opacity))

    # ---------- filtros de composición ----------
    def _perrito(self, launches, d_in, d_out, w, h, params, faces):
        """Copia la foto y pega el sprite (orejas + nariz + lengua) anclado a la nariz de cada cara."""
        self._drv.memcpy_dtod(d_out, d_in, w * h * 3)
        spr = self._sprites["dog"]
        for (fx, fy, fw, fh) in faces:
            s = DOG_EAR_SPAN * fw / DOG_EARS_WIDTH_PX * params["escala"]
            nose_x, nose_y = fx + 0.5 * fw, fy + 0.56 * fh
            self._blit(launches, d_out, w, h, spr, nose_x - DOG_NOSE[0] * s, nose_y - DOG_NOSE[1] * s,
                       spr["w"] * s, spr["h"] * s)

    def _batalla(self, launches, d_in, d_out, w, h, params, faces):
        """Look de videojuego + HUD: vida, minimapa, munición, logo, mira en cada cara y ¡HEADSHOT!."""
        block = (config.BLOCK_X, config.BLOCK_Y, 1)
        self._launch(launches, "grade_game", _grid(w, h, block), d_in, d_out, np.int32(w), np.int32(h),
                     np.float32(params["intensidad"]))
        m = min(w, h)
        pad = 0.03 * m
        sp = self._sprites

        def place(key, width, x, y, anchor=(0.0, 0.0)):
            spr = sp[key]
            hh = width * spr["h"] / spr["w"]
            self._blit(launches, d_out, w, h, spr, x - anchor[0] * width, y - anchor[1] * hh, width, hh, 0.95)
            return hh

        place("hud_health", 0.42 * m, pad, pad)
        place("hud_map", 0.24 * m, w - pad, pad, (1.0, 0.0))
        place("hud_ammo", 0.30 * m, w - pad, h - pad, (1.0, 1.0))
        place("hud_logo", 0.40 * m, pad, h - pad, (0.0, 1.0))  # logo abajo a la izquierda
        targets = [(fx + fw / 2, fy + fh / 2, 1.35 * max(fw, fh)) for (fx, fy, fw, fh) in faces]
        if not targets:
            targets = [(w / 2, h / 2, 0.35 * m)]
        for cx, cy, size in targets:
            place("hud_crosshair", size, cx, cy, (0.5, 0.5))
        if faces:
            place("hud_banner", 0.62 * m, w / 2, h * 0.74, (0.5, 0.5))

    def _don_bosco(self, launches, d_in, d_out, w, h, params, faces):
        """Pega tu cara en el bebé que Don Bosco carga (plantilla 1: foto clásica, 2: campus UPS)."""
        drv = self._drv
        tpl = self._templates[params["escena"]]
        th, tw = tpl["shape"][:2]
        drv.memcpy_dtod(d_out, tpl["d"], tw * th * 3)
        fx, fy, fw, fh = max(faces, key=lambda f: f[2] * f[3])
        # rectángulo fuente: la caja de OpenCV ampliada para incluir frente y barbilla
        sx0, sy0, sW, sH = fx - 0.08 * fw, fy - 0.18 * fh, 1.16 * fw, 1.32 * fh
        # 1) tono medio de la cara (reducción en GPU)
        d_sums = drv.mem_alloc(3 * 4)
        try:
            drv.memset_d32(d_sums, 0, 3)
            rx, ry, rw, rh = int(fx + 0.2 * fw), int(fy + 0.25 * fh), max(1, int(0.6 * fw)), max(1, int(0.55 * fh))
            block = (config.BLOCK_X, config.BLOCK_Y, 1)
            self._launch(launches, "region_sum", _grid(rw, rh, block), d_in, np.int32(w), np.int32(h),
                         np.int32(rx), np.int32(ry), np.int32(rw), np.int32(rh), d_sums)
            sums = np.empty(3, np.float32)
            drv.memcpy_dtoh(sums, d_sums)
        finally:
            d_sums.free()
        mean = np.maximum(sums / float(rw * rh), 1.0)
        k = params["tono"]
        gains = np.clip(1.0 + k * (tpl["skin"] / mean - 1.0), 0.6, 1.6)
        sepia = k if tpl["sepia"] else 0.0
        # 2) pegar la cara en la elipse de la cabeza del bebé
        cx, cy, erx, ery = tpl["ellipse"]
        self._launch(launches, "face_paste", _grid(int(2 * erx) + 2, int(2 * ery) + 2, block),
                     d_out, np.int32(tw), np.int32(th), d_in, np.int32(w), np.int32(h),
                     np.float32(sx0), np.float32(sy0), np.float32(sW), np.float32(sH),
                     np.float32(cx), np.float32(cy), np.float32(erx), np.float32(ery),
                     np.float32(gains[0]), np.float32(gains[1]), np.float32(gains[2]),
                     np.float32(sepia), np.float32(0.22))


def _grid(w, h, block):
    return ((w + block[0] - 1) // block[0], (h + block[1] - 1) // block[1], 1)
