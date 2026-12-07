"""Genera las imágenes de prueba de carga: una por VU con tamaño ÚNICO.

Cada VU sube siempre su propia imagen (ancho 240+i, alto 180+i). Así, al descargar el
resultado, el tamaño del PNG identifica a qué solicitud pertenece: si llegara la imagen
de otro usuario/solicitud, la verificación de integridad falla.

Las imágenes son pequeñas (~250 px, JPG ~20 KB) para no llenar Supabase Storage.
"""
from pathlib import Path

import numpy as np
from PIL import Image

N = 48  # máximo de VUs simultáneos del script
out = Path(__file__).parent / "img"
out.mkdir(exist_ok=True)
rng = np.random.default_rng(7)
for i in range(N):
    w, h = 240 + i, 180 + i
    y, x = np.mgrid[0:h, 0:w]
    base = np.stack([x * 255 / w, y * 255 / h, (x + y) * 127 / (w + h) + 64], axis=-1)
    # bordes (rectángulos) para que nitidez/laplaciano tengan algo que realzar
    base[h // 4: h // 2, w // 4: w // 2] = [230, 40, 60]
    base[h // 2: 3 * h // 4, w // 2: 3 * w // 4] = [20, 20, 200]
    img = np.clip(base + rng.normal(0, 6, base.shape), 0, 255).astype(np.uint8)
    Image.fromarray(img).save(out / f"vu_{i:02d}.jpg", quality=85)
print(f"{N} imágenes en {out}")
