"""Lectura/validación/escritura de imágenes (Pillow solo para I/O; los filtros van en GPU)."""
import io

import numpy as np
from PIL import Image, ImageOps

from . import config

Image.MAX_IMAGE_PIXELS = None  # validamos nosotros contra config.MAX_PIXELS


class BadImage(ValueError):
    pass


class TooLarge(ValueError):
    pass


def detect_format(data: bytes):
    """Formato real por cabecera (magic bytes), ignorando extensión/Content-Type."""
    if data[:8] == b"\x89PNG\r\n\x1a\n":
        return "PNG"
    if data[:3] == b"\xff\xd8\xff":
        return "JPEG"
    if data[:4] == b"RIFF" and data[8:12] == b"WEBP":
        return "WEBP"
    return None


def decode(data: bytes) -> np.ndarray:
    fmt = detect_format(data)
    if fmt is None:
        raise BadImage("Formato no soportado o archivo corrupto/falso. Se aceptan PNG, JPEG y WEBP (por cabecera real).")
    try:
        img = Image.open(io.BytesIO(data))
        w, h = img.size  # solo lee cabecera
    except Exception as e:  # noqa: BLE001
        raise BadImage(f"No se pudo leer la imagen: {e}") from e
    if w > config.MAX_WIDTH or h > config.MAX_HEIGHT or w * h > config.MAX_PIXELS:
        raise TooLarge(f"Dimensiones {w}x{h} exceden el máximo {config.MAX_WIDTH}x{config.MAX_HEIGHT}")
    try:
        img = ImageOps.exif_transpose(img)
        img = img.convert("RGB")  # descarta alfa
        return np.asarray(img, dtype=np.uint8)
    except Exception as e:  # noqa: BLE001
        raise BadImage(f"Imagen corrupta: {e}") from e


def encode_png(rgb: np.ndarray) -> bytes:
    buf = io.BytesIO()
    Image.fromarray(rgb, "RGB").save(buf, format="PNG")
    return buf.getvalue()
