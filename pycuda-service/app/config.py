import os

MAX_UPLOAD_MB = float(os.getenv("MAX_UPLOAD_MB", "10"))
MAX_WIDTH = int(os.getenv("MAX_WIDTH", "4096"))
MAX_HEIGHT = int(os.getenv("MAX_HEIGHT", "4096"))
MAX_PIXELS = int(os.getenv("MAX_PIXELS", str(4096 * 4096)))
# Solicitudes admitidas (en ejecución + en cola). Si se supera -> 429.
MAX_PENDING = int(os.getenv("MAX_PENDING", "4"))
JOBS_DIR = os.getenv("JOBS_DIR", os.path.join(os.path.dirname(os.path.dirname(__file__)), "data", "jobs"))
JOB_TTL_SECONDS = int(os.getenv("JOB_TTL_SECONDS", "3600"))
BLOCK_X = 16
BLOCK_Y = 16
# En Windows con Visual Studio más nuevo que el soportado por CUDA 12.5 se necesita esta opción.
NVCC_OPTIONS = os.getenv("NVCC_OPTIONS", "-allow-unsupported-compiler").split()
ASSETS_DIR = os.getenv("ASSETS_DIR", os.path.join(os.path.dirname(os.path.dirname(__file__)), "assets"))
