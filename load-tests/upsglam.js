// UPSGlam · prueba de carga del flujo completo con k6.
//
// Qué mide: desde que el cliente envía la foto (POST /api/jobs) hasta que el resultado
// está DESCARGABLE (GET result_url en Supabase Storage). Además separa cada etapa con los
// tiempos que devuelve el backend en `timings`:
//   queue_wait_ms  espera en la cola FIFO de la GPU
//   gpu_time_ms    kernels CUDA (eventos CUDA)
//   service_ms     total dentro del servicio PyCUDA (decodificar + cola + GPU + codificar PNG)
//   gpu_call_ms    llamada backend -> GPU (incluye red interna y descarga del PNG)
//   storage_ms     subida de original + resultado a Supabase Storage (en paralelo)
//   db_ms          INSERT en processing_jobs
//
// Etapas (escenarios secuenciales):
//   calentamiento (1 VU) -> baja (2) -> media (4) -> alta (8) -> repeticion (4, repite "media")
//   -> estres escalonado (12, 16, 24, 32 VUs) -> recuperacion (2)
// Criterio de parada predefinido: si en cualquier escalón de estrés más del 20 % de las
// solicitudes falla por algo distinto de 429 (rechazo controlado), la prueba se aborta.
// El 429 SERVER_BUSY es la política de concurrencia esperada (cola llena), no un fallo.
//
// Integridad: cada VU sube su propia imagen de tamaño único (img/vu_NN.jpg) y se verifica
// que el PNG descargado tenga exactamente ese ancho y alto (cabecera IHDR) y que sea idéntico
// (SHA-256) al resultado de referencia generado sin concurrencia en setup().
//
// Uso (ver run.ps1):  k6 run -e BASE_URL=... -e UPS_EMAIL=... -e UPS_PASSWORD=... upsglam.js

import http from 'k6/http';
import { check, sleep } from 'k6';
import exec from 'k6/execution';
import crypto from 'k6/crypto';
import { Trend, Rate, Counter } from 'k6/metrics';

const BASE = __ENV.BASE_URL || 'http://backend:8080';
// Escenario representativo FIJO: filtro "media" con su parámetro por defecto (radius=7, máscara 15x15):
// es el filtro base más costoso (225 lecturas por canal y píxel), así que acota por arriba a los demás.
// FILTERS=media,nitidez,laplaciano permite una mezcla, pero las cifras del informe usan solo "media".
const FILTERS = (__ENV.FILTERS || 'media').split(',');
const N_IMG = 48;
const SLOT = __ENV.SLOT || '45s'; // duración de cada nivel de carga

// Imágenes cargadas una vez (contexto init). open() devuelve ArrayBuffer con 'b'.
const IMAGES = [];
for (let i = 0; i < N_IMG; i++) {
  const n = String(i).padStart(2, '0');
  IMAGES.push({ data: open(`./img/vu_${n}.jpg`, 'b'), w: 240 + i, h: 180 + i, name: `vu_${n}.jpg` });
}

// ---- métricas propias ----
const e2e = new Trend('e2e_ms', true);            // POST + descarga del resultado
const post = new Trend('post_ms', true);          // solo POST /api/jobs (HTTP)
const download = new Trend('download_ms', true);  // GET result_url
const queueWait = new Trend('queue_wait_ms', true);
const gpuKernel = new Trend('gpu_kernel_ms', true);
const service = new Trend('gpu_service_ms', true);
const gpuCall = new Trend('gpu_call_ms', true);
const storage = new Trend('storage_ms', true);
const db = new Trend('db_ms', true);
const rejected = new Rate('rechazo_429');         // rechazo controlado por cola llena
const otherErr = new Rate('errores_otros');       // cualquier fallo que NO sea 429
const integrity = new Rate('integridad_ok');      // el PNG descargado corresponde a la solicitud
const completed = new Counter('completados');

// ---- escenarios ----
const stages = [
  ['calentamiento', 1, '20s'],
  ['carga_baja', 2, SLOT],
  ['carga_media', 4, SLOT],
  ['carga_alta', 8, SLOT],
  ['repeticion_media', 4, SLOT],
  ['estres_12', 12, '20s'],
  ['estres_16', 16, '20s'],
  ['estres_24', 24, '20s'],
  ['estres_32', 32, '20s'],
  ['recuperacion', 2, SLOT],
];
const secs = (d) => parseInt(d, 10) * (d.endsWith('m') ? 60 : 1);
const scenarios = {};
const thresholds = {
  // Umbral global informativo: el 95 % del flujo completo debajo de 10 s.
  'e2e_ms{scenario:carga_media}': ['p(95)<10000'],
  integridad_ok: ['rate==1'],
};
let start = 0;
for (const [name, vus, dur] of stages) {
  scenarios[name] = {
    executor: 'constant-vus', vus, duration: dur, startTime: `${start}s`,
    gracefulStop: '15s', exec: 'flujo', tags: { nivel: name, vus: String(vus) },
  };
  if (name.startsWith('estres')) {
    // Criterio de parada predefinido.
    thresholds[`errores_otros{scenario:${name}}`] = [{ threshold: 'rate<0.2', abortOnFail: true, delayAbortEval: '10s' }];
  }
  start += secs(dur) + 5; // 5 s de separación para que la cola se vacíe entre niveles
}

export const options = {
  scenarios,
  thresholds,
  setupTimeout: '300s', // incluye generar las 48 referencias
  summaryTrendStats: ['min', 'med', 'avg', 'p(90)', 'p(95)', 'p(99)', 'max', 'count'],
};

// Login UNA vez; todos los VUs comparten el token (el JWT dura 1 h, la prueba ~7 min).
export function setup() {
  if (__ENV.TOKEN) return { token: __ENV.TOKEN };
  const r = http.post(`${BASE}/api/auth/login`,
    JSON.stringify({ email: __ENV.UPS_EMAIL, password: __ENV.UPS_PASSWORD }),
    { headers: { 'Content-Type': 'application/json' }, tags: { name: 'login' } });
  if (r.status !== 200) exec.test.abort(`login falló: ${r.status} ${r.body}`);
  const h = http.get(`${BASE}/api/health`);
  console.log(`health: ${h.status} ${h.body}`);
  const token = r.json('access_token');
  return { token, refs: referencias(token) };
}

// Resultado previamente validado: antes de la carga, cada imagen se procesa UNA vez, sin
// concurrencia, y se guarda el SHA-256 del PNG. Bajo carga, cada resultado debe ser idéntico
// bit a bit a su referencia (los kernels son deterministas: mismo orden de suma por hilo).
function referencias(token) {
  const refs = {};
  for (const f of FILTERS) {
    for (let i = 0; i < N_IMG; i++) {
      const img = IMAGES[i];
      const r = http.post(`${BASE}/api/jobs`, { file: http.file(img.data, img.name, 'image/jpeg'), filter: f },
        { headers: { Authorization: `Bearer ${token}` }, tags: { name: 'referencia' }, timeout: '90s' });
      if (r.status !== 201) exec.test.abort(`no se pudo generar la referencia ${img.name}/${f}: ${r.status} ${r.body}`);
      const job = r.json();
      const d = http.get(job.result_url, { responseType: 'binary', tags: { name: 'referencia' } });
      const size = pngSize(d.body);
      if (d.status !== 200 || !size || size.w !== img.w || size.h !== img.h) {
        exec.test.abort(`referencia inválida ${img.name}/${f}: ${d.status} ${JSON.stringify(size)}`);
      }
      refs[`${f}/${i}`] = crypto.sha256(d.body, 'hex');
    }
  }
  console.log(`referencias generadas: ${Object.keys(refs).length}`);
  return refs;
}

function pngSize(buf) {
  const b = new Uint8Array(buf);
  if (b.length < 24 || b[1] !== 0x50 || b[2] !== 0x4e || b[3] !== 0x47) return null; // "PNG"
  const u32 = (o) => ((b[o] << 24) | (b[o + 1] << 16) | (b[o + 2] << 8) | b[o + 3]) >>> 0;
  return { w: u32(16), h: u32(20) };
}

export function flujo(data) {
  const vu = exec.vu.idInTest;
  const idx = (vu - 1) % N_IMG;
  const img = IMAGES[idx];
  const filter = FILTERS[exec.scenario.iterationInTest % FILTERS.length];
  const auth = { Authorization: `Bearer ${data.token}` };

  const t0 = Date.now();
  const r = http.post(`${BASE}/api/jobs`, {
    file: http.file(img.data, img.name, 'image/jpeg'),
    filter,
  }, { headers: auth, tags: { name: 'POST /api/jobs', filtro: filter }, timeout: '90s' });
  post.add(r.timings.duration, { filtro: filter });

  if (r.status === 429) {
    rejected.add(1);
    otherErr.add(0);
    sleep(1); // el cliente reintenta más tarde (backoff)
    return;
  }
  rejected.add(0);
  if (r.status !== 201) {
    otherErr.add(1);
    console.warn(`VU${vu} ${filter} -> ${r.status} ${String(r.body).slice(0, 160)}`);
    sleep(1);
    return;
  }

  const job = r.json();
  const tg = { filtro: filter, job: String(job.id) }; // job.id == X-Request-Id en los logs de la GPU
  const d = http.get(job.result_url, { responseType: 'binary', tags: { name: 'GET result_url' }, timeout: '60s' });
  download.add(d.timings.duration, tg);
  const size = d.status === 200 ? pngSize(d.body) : null;
  const okImg = check(null, {
    'resultado descargable (200)': () => d.status === 200,
    'JSON con el tamaño de la imagen enviada': () => job.width === img.w && job.height === img.h,
    'PNG descargado corresponde a la solicitud': () => size !== null && size.w === img.w && size.h === img.h,
    'estado COMPLETED': () => job.status === 'COMPLETED',
    'idéntico al resultado de referencia (SHA-256)': () =>
      d.status === 200 && data.refs[`${filter}/${idx}`] === crypto.sha256(d.body, 'hex'),
  });
  integrity.add(okImg ? 1 : 0, tg);
  otherErr.add(d.status === 200 ? 0 : 1);
  if (!okImg) console.error(`INTEGRIDAD VU${vu} job=${job.id} esperado ${img.w}x${img.h} obtuvo ${JSON.stringify(size)}`);

  e2e.add(Date.now() - t0, tg);
  completed.add(1, tg);
  const t = job.timings || {};
  if (t.queue_wait_ms != null) queueWait.add(t.queue_wait_ms, tg);
  if (t.gpu_time_ms != null) gpuKernel.add(t.gpu_time_ms, tg);
  if (t.service_ms != null) service.add(t.service_ms, tg);
  if (t.gpu_call_ms != null) gpuCall.add(t.gpu_call_ms, tg);
  if (t.storage_ms != null) storage.add(t.storage_ms, tg);
  if (t.db_ms != null) db.add(t.db_ms, tg);

  sleep(0.5); // "tiempo de pensar" del usuario entre fotos
}
