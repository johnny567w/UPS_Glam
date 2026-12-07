# Servicio PyCUDA. Imagen "devel" porque PyCUDA compila los kernels con nvcc al arrancar (SourceModule).
# Requiere un host con GPU NVIDIA + NVIDIA Container Toolkit (en Windows: Docker Desktop con WSL2).
FROM nvidia/cuda:12.5.1-devel-ubuntu24.04

ENV DEBIAN_FRONTEND=noninteractive \
    PYTHONUNBUFFERED=1 \
    PIP_NO_CACHE_DIR=1 \
    CUDA_ROOT=/usr/local/cuda

RUN apt-get update \
 && apt-get install -y --no-install-recommends python3 python3-venv python3-dev build-essential \
 && rm -rf /var/lib/apt/lists/*

RUN python3 -m venv /opt/venv
ENV PATH=/opt/venv/bin:$PATH

WORKDIR /app
COPY requirements.txt .
RUN pip install -r requirements.txt pytest==9.2.0

COPY app ./app
COPY assets ./assets
COPY tests ./tests

# Usuario sin privilegios; data/ guarda los resultados temporales por job (se limpian por TTL).
RUN useradd -m -u 10001 app && mkdir -p /app/data/jobs && chown -R app /app/data
USER app

ENV PORT=8000 \
    JOBS_DIR=/app/data/jobs \
    NVCC_OPTIONS=""

EXPOSE 8000
# Sano solo si CUDA inicializó de verdad (sin GPU /health responde status=cuda_unavailable).
HEALTHCHECK --interval=15s --timeout=5s --start-period=60s --retries=3 \
  CMD python -c "import json,urllib.request,sys; d=json.load(urllib.request.urlopen('http://localhost:8000/health')); sys.exit(0 if d['status']=='ok' else 1)"

CMD ["uvicorn", "app.main:app", "--host", "0.0.0.0", "--port", "8000"]
