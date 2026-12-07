"""Convierte el logo (letras claras sobre fondo negro) en un sprite RGBA con fondo transparente.

Uso:  python make_logo.py <logo_fondo_negro.png>   -> genera hud_logo.png
Se ejecuta una sola vez al preparar los assets; el servicio solo carga el PNG resultante.
"""
import sys
from pathlib import Path

import numpy as np
from PIL import Image

src = np.asarray(Image.open(sys.argv[1]).convert("RGB")).astype(np.float32)
mx = src.max(axis=2)
# Luminance key: negro (< 35) transparente, rampa hasta opaco en 110 para conservar el textura "grunge".
alpha = np.clip((mx - 35.0) / (110.0 - 35.0), 0.0, 1.0)
# Des-premultiplicar: el color original estaba mezclado con negro.
rgb = np.where(alpha[..., None] > 0, np.clip(src / np.maximum(alpha[..., None], 1e-3), 0, 255), 0)
out = np.dstack([rgb, alpha * 255]).astype(np.uint8)
ys, xs = np.nonzero(out[..., 3] > 8)
out = out[ys.min():ys.max() + 1, xs.min():xs.max() + 1]
dst = Path(__file__).parent / "hud_logo.png"
Image.fromarray(out, "RGBA").save(dst, optimize=True)
print(dst, out.shape)
