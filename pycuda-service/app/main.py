import asyncio
import json
import logging
import os
import re
import shutil
import time
import uuid
from contextlib import asynccontextmanager

from fastapi import FastAPI, File, Form, Header, UploadFile
from fastapi.responses import FileResponse, JSONResponse

from . import config, faces, filters, images
from .engine import CudaFailure, CudaUnavailable, GpuWorker, QueueFull

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(message)s")
log = logging.getLogger("pycuda-service")

worker = GpuWorker()
JOBS: dict = {}  # job_id -> registro (estado, métricas, ruta del resultado)
REQUEST_ID_RE = re.compile(r"^[A-Za-z0-9_-]{8,64}$")
FACE_FILTERS = {"perrito", "batalla", "don_bosco"}


@asynccontextmanager
async def lifespan(_: FastAPI):
    os.makedirs(config.JOBS_DIR, exist_ok=True)
    await asyncio.to_thread(worker.start)
    if worker.available:
        log.info("CUDA listo: %s", worker.device_info)
    else:
        log.error(worker.init_error)
    yield


app = FastAPI(title="UPSGlam PyCUDA Service", version="0.1.0", lifespan=lifespan)


def error(status: int, code: str, detail: str, job_id=None, metrics=None):
    return JSONResponse(
        status_code=status,
        content={"error": code, "detail": detail, "job_id": job_id, "status": "FAILED", "metrics": metrics},
    )


def cleanup_old_jobs():
    now = time.time()
    for jid in [j for j, r in JOBS.items() if now - r["created_at"] > config.JOB_TTL_SECONDS]:
        shutil.rmtree(os.path.join(config.JOBS_DIR, jid), ignore_errors=True)
        JOBS.pop(jid, None)


@app.get("/health")
def health():
    return {
        "status": "ok" if worker.available else "cuda_unavailable",
        "cuda_error": worker.init_error,
        "device": worker.device_info,
        "pending": worker.pending,
        "max_pending": config.MAX_PENDING,
        "limits": {
            "max_upload_mb": config.MAX_UPLOAD_MB,
            "max_width": config.MAX_WIDTH,
            "max_height": config.MAX_HEIGHT,
        },
    }


@app.get("/filters")
def list_filters():
    return filters.catalog()


@app.post("/process")
async def process(
    file: UploadFile = File(...),
    filter: str = Form(...),
    params: str = Form("{}"),
    x_request_id: str | None = Header(default=None),
):
    t0 = time.perf_counter()
    cleanup_old_jobs()
    job_id = x_request_id if x_request_id and REQUEST_ID_RE.match(x_request_id) else uuid.uuid4().hex
    if job_id in JOBS:
        return error(400, "DUPLICATE_REQUEST_ID", "X-Request-Id ya utilizado", job_id)

    # 1) parámetros / filtro
    try:
        raw = json.loads(params or "{}")
    except json.JSONDecodeError:
        return error(422, "INVALID_PARAMS", "'params' no es JSON válido", job_id)
    try:
        spec, clean = filters.resolve(filter, raw)
    except filters.InvalidFilter as e:
        return error(422, "INVALID_FILTER", str(e), job_id)
    except filters.InvalidParams as e:
        return error(422, "INVALID_PARAMS", str(e), job_id)

    # 2) lectura con límite de peso
    limit = int(config.MAX_UPLOAD_MB * 1024 * 1024)
    data = bytearray()
    while chunk := await file.read(1024 * 1024):
        data += chunk
        if len(data) > limit:
            return error(413, "FILE_TOO_LARGE", f"El archivo excede {config.MAX_UPLOAD_MB} MB", job_id)

    # 3) validación y decodificación (fuera del hilo CUDA)
    try:
        rgb = await asyncio.to_thread(images.decode, bytes(data))
    except images.BadImage as e:
        return error(400, "INVALID_IMAGE", str(e), job_id)
    except images.TooLarge as e:
        return error(413, "IMAGE_TOO_LARGE", str(e), job_id)

    # 4) localización de caras (CPU, solo cajas) para los filtros de composición
    found = []
    if spec.name in FACE_FILTERS:
        found = await asyncio.to_thread(faces.detect, rgb)
        log.info("job=%s filter=%s faces=%d", job_id, spec.name, len(found))
        if spec.needs_face and not found:
            return error(422, "NO_FACE", "No se detectó ninguna cara de frente. Usa una foto con la cara visible y bien iluminada.", job_id)

    # 5) GPU
    try:
        fut = worker.submit(spec.name, rgb, clean, found)
    except CudaUnavailable as e:
        return error(503, "CUDA_UNAVAILABLE", str(e), job_id)
    except QueueFull as e:
        resp = error(429, "SERVER_BUSY", str(e), job_id)
        resp.headers["Retry-After"] = "2"
        return resp

    job_dir = os.path.join(config.JOBS_DIR, job_id)
    try:
        out, metrics = await asyncio.wrap_future(fut)
    except CudaFailure as e:
        log.error("job=%s filter=%s FAILED: %s metrics=%s", job_id, spec.name, e, e.metrics)
        JOBS[job_id] = {"status": "FAILED", "created_at": time.time(), "metrics": e.metrics, "error": str(e)}
        return error(500, "CUDA_ERROR", str(e), job_id, e.metrics)

    png = await asyncio.to_thread(images.encode_png, out)
    os.makedirs(job_dir, exist_ok=True)
    result_path = os.path.join(job_dir, "result.png")
    with open(result_path, "wb") as f:
        f.write(png)

    metrics["params"] = clean
    metrics["service_ms"] = round((time.perf_counter() - t0) * 1000, 3)  # total dentro del servicio GPU
    JOBS[job_id] = {"status": "COMPLETED", "created_at": time.time(), "metrics": metrics, "path": result_path}
    log.info("job=%s filter=%s COMPLETED metrics=%s", job_id, spec.name, json.dumps(metrics))
    return {
        "job_id": job_id,
        "request_id": job_id,
        "status": "COMPLETED",
        "metrics": metrics,
        "result_url": f"/jobs/{job_id}/result",
    }


@app.get("/jobs/{job_id}")
def get_job(job_id: str):
    r = JOBS.get(job_id)
    if r is None:
        return error(404, "JOB_NOT_FOUND", "Job inexistente o expirado", job_id)
    return {"job_id": job_id, "status": r["status"], "metrics": r["metrics"], "error": r.get("error")}


@app.get("/jobs/{job_id}/result")
def get_result(job_id: str):
    r = JOBS.get(job_id)
    if r is None or r["status"] != "COMPLETED":
        return error(404, "RESULT_NOT_FOUND", "Resultado inexistente, fallido o expirado", job_id)
    return FileResponse(r["path"], media_type="image/png")
