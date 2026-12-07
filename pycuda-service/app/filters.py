"""Catálogo de filtros y validación de parámetros."""
from dataclasses import dataclass


@dataclass(frozen=True)
class ParamSpec:
    name: str
    type: str  # "int" | "float"
    default: float
    min: float
    max: float
    description: str


@dataclass(frozen=True)
class FilterSpec:
    name: str
    display_name: str
    classification: str
    description: str
    params: tuple
    needs_face: bool = False


FILTERS = {
    "media": FilterSpec(
        "media", "Media", "convolución",
        "Suavizado por promedio con máscara cuadrada (2r+1)x(2r+1), coeficientes 1/n. Borde: replicate.",
        (ParamSpec("radius", "int", 7, 1, 7, "Radio de la máscara (tamaño = 2r+1)"),),
    ),
    "nitidez": FilterSpec(
        "nitidez", "Nitidez", "convolución",
        "Realce 3x3 [0 -a 0; -a 1+4a -a; 0 -a 0]. Borde: replicate. Saturación a [0,255].",
        (ParamSpec("amount", "float", 3.0, 0.0, 3.0, "Intensidad a del realce"),),
    ),
    "laplaciano": FilterSpec(
        "laplaciano", "Laplaciano", "convolución",
        "Detección de bordes: luminancia * máscara 3x3 [-1 -1 -1; -1 8 -1; -1 -1 -1], |resultado|*gain. Borde: replicate.",
        (ParamSpec("gain", "float", 4.0, 0.1, 4.0, "Ganancia aplicada a |laplaciano|"),),
    ),
    "perrito": FilterSpec(
        "perrito", "Perrito", "composición",
        "Orejas, nariz y lengua de perrito sobre cada cara detectada (hasta 5). Kernel blit_rgba: "
        "escalado bilineal del sprite RGBA y mezcla out=out(1-a)+s*a. Requiere al menos una cara.",
        (ParamSpec("escala", "float", 1.0, 0.6, 1.6, "Tamaño del sprite respecto a la cara"),),
        needs_face=True,
    ),
    "batalla": FilterSpec(
        "batalla", "Modo Batalla", "transformación de color + composición",
        "Look de videojuego (saturación 1+0.8k, contraste 1+0.35k, tinte cálido, viñeta) y HUD: vida, "
        "minimapa, munición, logo Free Fire, mira roja sobre cada cara y ¡HEADSHOT!. Sin caras la mira va al centro.",
        (ParamSpec("intensidad", "float", 0.7, 0.0, 1.0, "Intensidad k del look de videojuego"),),
    ),
    "don_bosco": FilterSpec(
        "don_bosco", "Don Bosco", "composición (identidad UPS)",
        "Tu cara en el bebé que carga Don Bosco. region_sum (reducción en memoria compartida) mide el tono "
        "de la cara; face_paste la pega en una elipse con borde suavizado, igualando color y sepia.",
        (ParamSpec("escena", "int", 1, 1, 2, "1 = foto clásica, 2 = campus UPS"),
         ParamSpec("tono", "float", 0.7, 0.0, 1.0, "Cuánto se ajusta el color de la cara a la escena")),
        needs_face=True,
    ),
}


class InvalidFilter(ValueError):
    pass


class InvalidParams(ValueError):
    pass


def resolve(filter_name: str, raw_params: dict):
    spec = FILTERS.get(filter_name)
    if spec is None:
        raise InvalidFilter(f"Filtro '{filter_name}' no existe. Disponibles: {', '.join(FILTERS)}")
    if not isinstance(raw_params, dict):
        raise InvalidParams("'params' debe ser un objeto JSON")
    known = {p.name for p in spec.params}
    unknown = set(raw_params) - known
    if unknown:
        raise InvalidParams(f"Parámetros desconocidos para '{filter_name}': {sorted(unknown)}")
    out = {}
    for p in spec.params:
        value = raw_params.get(p.name, p.default)
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise InvalidParams(f"'{p.name}' debe ser numérico")
        if p.type == "int":
            if int(value) != value:
                raise InvalidParams(f"'{p.name}' debe ser entero")
            value = int(value)
        else:
            value = float(value)
        if not (p.min <= value <= p.max):
            raise InvalidParams(f"'{p.name}'={value} fuera de rango [{p.min}, {p.max}]")
        out[p.name] = value
    return spec, out


def catalog():
    return [
        {
            "name": f.name,
            "display_name": f.display_name,
            "classification": f.classification,
            "description": f.description,
            "params": [p.__dict__ for p in f.params],
            "needs_face": f.needs_face,
        }
        for f in FILTERS.values()
    ]
