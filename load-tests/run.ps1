# UPSGlam · ejecuta la prueba de carga contra el stack de docker-compose y genera el resumen.
# Requisitos: `docker compose up -d` en la raíz del proyecto (upsglam_backend + upsglam_pycuda sanos).
# Uso (desde la carpeta load-tests):   .\run.ps1
# Pide correo y contraseña de una cuenta de UPSGlam; no se guardan en ningún archivo.
param([string]$Slot = "45s")

$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
New-Item -ItemType Directory -Force results | Out-Null
if (-not (Test-Path img\vu_00.jpg)) { .\.venv\Scripts\python gen_images.py }

$env:UPS_EMAIL = Read-Host "Correo de la cuenta de prueba"
$sec = Read-Host "Contraseña" -AsSecureString
$env:UPS_PASSWORD = [Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))

$inicio = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
# En Windows PowerShell 5.1 la salida de error de un programa nativo (k6 escribe ahí su progreso)
# se vuelve excepción si ErrorActionPreference=Stop; desde aquí se continúa y se revisa $LASTEXITCODE.
$ErrorActionPreference = "Continue"
# Si una corrida anterior se interrumpió, su contenedor puede seguir vivo y escribir en el mismo CSV.
docker rm -f upsglam_k6 *> $null
$k6code = $null
try {
    # k6 corre DENTRO de la red upsglam_net y llama al backend por su nombre de servicio.
    # -e VAR sin valor hereda la variable del entorno: la contraseña no queda en la línea de comandos.
    docker run --rm --name upsglam_k6 --network upsglam_net `
        -v "${PWD}:/scripts" -w /scripts `
        -e UPS_EMAIL -e UPS_PASSWORD -e BASE_URL=http://backend:8080 -e SLOT=$Slot `
        grafana/k6:latest run --out csv=results/k6.csv --summary-export results/k6_summary.json upsglam.js `
        2>&1 | ForEach-Object { "$_" } | Tee-Object results\k6_consola.txt
    $k6code = $LASTEXITCODE
    # Tee-Object de PowerShell 5.1 escribe UTF-16; se reescribe en UTF-8 para poder analizarlo.
    $txt = Get-Content results\k6_consola.txt
    $txt | Set-Content -Encoding utf8 results\k6_consola.txt
    Write-Host "k6 terminó con código $k6code (99 = umbral no cumplido; la prueba igual se analiza)"
} finally {
    Remove-Item Env:UPS_PASSWORD -ErrorAction SilentlyContinue
    docker rm -f upsglam_k6 *> $null   # Ctrl-C en PowerShell no detiene el contenedor por sí solo
}
if ($k6code -eq 108) {
    Write-Host "La prueba se abortó (por ejemplo, login fallido). No se genera resumen." -ForegroundColor Red
    exit 1
}

# Logs de ambos servicios durante la prueba: permiten correlacionar cada job.id (k6) con su request_id en la GPU.
cmd /c "docker logs --since $inicio upsglam_pycuda > results\log_pycuda.txt 2>&1"
cmd /c "docker logs --since $inicio upsglam_backend > results\log_backend.txt 2>&1"

.\.venv\Scripts\python analyze.py results\k6.csv ([int]($Slot -replace '\D', ''))
Write-Host "`nListo: results\resumen.md y results\graficas\*.png"
