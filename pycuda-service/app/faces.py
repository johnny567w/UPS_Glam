"""Localización de caras (CPU, OpenCV Haar cascade).

Solo devuelve DÓNDE están las caras (cajas x, y, w, h). No modifica píxeles: toda la
transformación de la imagen (escalado, mezcla alfa, color) la hacen los kernels CUDA.
Se trabaja sobre una copia reducida en gris para que sea rápido.
"""
import threading

import cv2
import numpy as np

_MAX_SIDE = 800
_MAX_FACES = 5
_local = threading.local()  # CascadeClassifier no es seguro entre hilos: uno por hilo


def _cascade():
    c = getattr(_local, "cascade", None)
    if c is None:
        c = cv2.CascadeClassifier(cv2.data.haarcascades + "haarcascade_frontalface_default.xml")
        _local.cascade = c
    return c


def detect(rgb: np.ndarray):
    h, w = rgb.shape[:2]
    scale = min(1.0, _MAX_SIDE / max(w, h))
    small = cv2.resize(rgb, (int(w * scale), int(h * scale)), interpolation=cv2.INTER_AREA) if scale < 1 else rgb
    gray = cv2.equalizeHist(cv2.cvtColor(small, cv2.COLOR_RGB2GRAY))
    min_side = max(24, int(0.08 * min(gray.shape)))
    boxes = _cascade().detectMultiScale(gray, scaleFactor=1.1, minNeighbors=6, minSize=(min_side, min_side))
    faces = [tuple(float(v) / scale for v in b) for b in boxes]
    faces.sort(key=lambda f: f[2] * f[3], reverse=True)
    return faces[:_MAX_FACES]
