"""Pruebas con matrices pequeñas de resultado conocido para los kernels de composición (requieren GPU)."""
import numpy as np
import pytest

from tests.test_kernels import pytestmark, worker  # noqa: F401  (misma GPU y mismo skip)

B = (16, 16, 1)


def grid(w, h):
    return ((w + 15) // 16, (h + 15) // 16, 1)


def gpu(fn):
    """Ejecuta fn(drv, kernels) en el hilo CUDA del worker."""
    return worker.call(lambda wk: fn(wk._drv, wk._kernels))


def run_kernel(name, img, *args, out_shape=None, extra=(), grid_wh=None):
    """img: uint8 HxWx3. Devuelve la salida (in-place si out_shape es None)."""
    def body(drv, k):
        d_img = drv.to_device(np.ascontiguousarray(img))
        bufs = [drv.to_device(np.ascontiguousarray(e)) for e in extra]
        d_out = drv.mem_alloc(int(np.prod(out_shape))) if out_shape else None
        targets = (d_img, d_out) if d_out is not None else (d_img,)
        gw, gh = grid_wh or (img.shape[1], img.shape[0])
        k[name](*targets, *args, *bufs, block=B, grid=grid(gw, gh))
        drv.Context.synchronize()
        res = np.empty(out_shape or img.shape, np.uint8)
        drv.memcpy_dtoh(res, d_out if d_out is not None else d_img)
        return res
    return gpu(body)


def test_grade_game_k0_es_identidad():
    rng = np.random.default_rng(3)
    img = rng.integers(0, 256, (9, 13, 3), dtype=np.uint8)
    out = run_kernel("grade_game", img, np.int32(13), np.int32(9), np.float32(0.0), out_shape=img.shape)
    assert (out == img).all()


def test_grade_game_satura_y_oscurece_bordes():
    img = np.full((32, 32, 3), 128, np.uint8)
    out = run_kernel("grade_game", img, np.int32(32), np.int32(32), np.float32(1.0), out_shape=img.shape)
    assert out[16, 16, 0] > out[0, 0, 0]  # viñeta: la esquina más oscura que el centro
    assert out[16, 16, 0] > out[16, 16, 2]  # tinte cálido: R > B


def test_blit_sprite_opaco_copia_exacta():
    img = np.zeros((8, 8, 3), np.uint8)
    spr = np.zeros((2, 2, 4), np.uint8)
    spr[..., 0] = 200
    spr[..., 3] = 255
    # sprite 2x2 opaco escalado a 4x4 en (2,2): ese bloque queda en R=200, el resto intacto
    def body(drv, k):
        d_img, d_spr = drv.to_device(img), drv.to_device(spr)
        k["blit_rgba"](d_img, np.int32(8), np.int32(8), d_spr, np.int32(2), np.int32(2),
                       np.int32(2), np.int32(2), np.int32(4), np.int32(4), np.float32(1.0), block=B, grid=grid(4, 4))
        return drv.from_device(d_img, img.shape, np.uint8)
    out = gpu(body)
    assert (out[2:6, 2:6, 0] == 200).all() and (out[2:6, 2:6, 1:] == 0).all()
    assert out[:2].sum() == 0 and out[6:].sum() == 0


def test_blit_alfa_cero_no_cambia_y_mezcla_media():
    img = np.full((4, 4, 3), 100, np.uint8)
    spr = np.zeros((1, 1, 4), np.uint8)
    spr[0, 0] = (200, 200, 200, 0)
    def body(drv, k, sprite, opacity):
        d_img, d_spr = drv.to_device(img), drv.to_device(sprite)
        k["blit_rgba"](d_img, np.int32(4), np.int32(4), d_spr, np.int32(1), np.int32(1),
                       np.int32(0), np.int32(0), np.int32(4), np.int32(4), np.float32(opacity), block=B, grid=grid(4, 4))
        return drv.from_device(d_img, img.shape, np.uint8)
    assert (gpu(lambda d, k: body(d, k, spr, 1.0)) == 100).all()
    spr2 = spr.copy()
    spr2[0, 0, 3] = 255
    assert (gpu(lambda d, k: body(d, k, spr2, 0.5)) == 150).all()  # 100*0.5 + 200*0.5


def test_region_sum_reduccion():
    img = np.zeros((40, 50, 3), np.uint8)
    img[5:25, 10:40] = (1, 2, 3)  # 20x30 = 600 píxeles
    def body(drv, k):
        d_img = drv.to_device(img)
        d_s = drv.to_device(np.zeros(3, np.float32))
        k["region_sum"](d_img, np.int32(50), np.int32(40), np.int32(10), np.int32(5), np.int32(30), np.int32(20),
                        d_s, block=B, grid=grid(30, 20))
        return drv.from_device(d_s, (3,), np.float32)
    assert gpu(body).tolist() == [600.0, 1200.0, 1800.0]


def test_face_paste_centro_opaco_y_fuera_intacto():
    dst = np.full((40, 40, 3), 10, np.uint8)
    src = np.full((20, 20, 3), 100, np.uint8)
    def body(drv, k, gain, tone):
        d_dst, d_src = drv.to_device(dst), drv.to_device(src)
        k["face_paste"](d_dst, np.int32(40), np.int32(40), d_src, np.int32(20), np.int32(20),
                        np.float32(0), np.float32(0), np.float32(20), np.float32(20),
                        np.float32(20), np.float32(20), np.float32(10), np.float32(10),
                        np.float32(gain), np.float32(gain), np.float32(gain), np.float32(tone), np.float32(0.2),
                        block=B, grid=grid(22, 22))
        return drv.from_device(d_dst, dst.shape, np.uint8)
    out = gpu(lambda d, k: body(d, k, 1.0, 0.0))
    assert (out[20, 20] == 100).all()          # centro: cara opaca
    assert (out[0, 0] == 10).all() and (out[20, 35] == 10).all()  # fuera de la elipse: plantilla intacta
    assert 10 < out[20, 29, 0] < 100           # borde suavizado
    out = gpu(lambda d, k: body(d, k, 1.2, 0.0))
    assert (out[20, 20] == 120).all()          # ganancia de color 1.2
    out = gpu(lambda d, k: body(d, k, 1.0, 1.0))
    assert out[20, 20].tolist() == [107, 94, 76]  # sepia: luma 100 * (1.07, 0.94, 0.76)


def test_pipelines_metricas_y_salida():
    img = np.full((64, 48, 3), 120, np.uint8)
    face = [(12.0, 16.0, 24.0, 24.0)]
    out, m = worker.submit("perrito", img, {"escala": 1.0}, face).result()
    assert out.shape == img.shape and (out != img).any()
    assert m["faces"] == 1 and m["gpu_time_ms"] > 0 and m["total_threads"] == sum(k["threads"] for k in m["kernels"])
    out, m = worker.submit("batalla", img, {"intensidad": 0.5}, []).result()
    assert out.shape == img.shape and m["kernels"][0]["kernel"] == "grade_game"
    out, m = worker.submit("don_bosco", img, {"escena": 1, "tono": 0.5}, face).result()
    assert out.shape == (1440, 1080, 3) and (m["width"], m["height"]) == (1080, 1440)
    assert [k["kernel"] for k in m["kernels"]] == ["region_sum", "face_paste"]


@pytest.mark.parametrize("name,params", [("perrito", {"escala": 2.0}), ("batalla", {"intensidad": -1}),
                                         ("don_bosco", {"escena": 3})])
def test_parametros_fuera_de_rango(name, params):
    from app import filters
    with pytest.raises(filters.InvalidParams):
        filters.resolve(name, params)
