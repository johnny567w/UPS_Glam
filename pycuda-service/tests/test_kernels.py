"""Pruebas con matrices pequeñas de resultado conocido (requieren GPU)."""
import numpy as np
import pytest

from app.engine import GpuWorker

worker = GpuWorker()
worker.start()
pytestmark = pytest.mark.skipif(not worker.available, reason="CUDA no disponible")


def run(name, rgb, **params):
    return worker.submit(name, rgb, params).result()


def test_media_imagen_constante_no_cambia():
    img = np.full((5, 7, 3), 100, np.uint8)
    out, m = run("media", img, radius=1)
    assert (out == 100).all()
    assert m["width"] == 7 and m["height"] == 5 and m["gpu_time_ms"] > 0


def test_media_centro_conocido():
    img = np.zeros((3, 3, 3), np.uint8)
    img[1, 1] = 90  # un píxel brillante: promedio 3x3 = 10
    out, _ = run("media", img, radius=1)
    assert (out[1, 1] == 10).all()


def test_nitidez_amount_cero_es_identidad():
    rng = np.random.default_rng(1)
    img = rng.integers(0, 256, (8, 9, 3), dtype=np.uint8)
    out, _ = run("nitidez", img, amount=0.0)
    assert (out == img).all()


def test_nitidez_satura():
    img = np.zeros((3, 3, 3), np.uint8)
    img[1, 1] = 200  # 200*(1+4) = 1000 -> 255
    out, _ = run("nitidez", img, amount=1.0)
    assert (out[1, 1] == 255).all()
    assert (out[0, 1] == 0).all()  # vecino: 0 - 200 -> recorte a 0


def test_laplaciano_plano_es_cero_y_punto_responde():
    flat = np.full((6, 6, 3), 77, np.uint8)
    out, _ = run("laplaciano", flat, gain=1.0)
    assert (out == 0).all()
    img = np.zeros((3, 3, 3), np.uint8)
    img[1, 1] = 10  # luma 10 -> 8*10 = 80
    out, _ = run("laplaciano", img, gain=1.0)
    assert (out[1, 1] == 80).all()


def test_metricas_grid_block():
    img = np.zeros((33, 17, 3), np.uint8)
    _, m = run("media", img, radius=1)
    assert m["block_dim"] == [16, 16, 1] and m["grid_dim"] == [2, 3, 1]
    assert m["total_threads"] == 16 * 16 * 2 * 3
