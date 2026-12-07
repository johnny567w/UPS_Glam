# UPSGlam · ejecuta la matriz funcional contra el stack local (docker compose up -d).
# Pide dos cuentas (A y B); las contraseñas no se guardan en ningún archivo.
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
foreach ($u in "A", "B") {
    Set-Item "Env:UPS_EMAIL_$u" (Read-Host "Correo de la cuenta $u")
    $sec = Read-Host "Contraseña de la cuenta $u" -AsSecureString
    Set-Item "Env:UPS_PASSWORD_$u" ([Runtime.InteropServices.Marshal]::PtrToStringAuto([Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec)))
}
$ErrorActionPreference = "Continue"
try {
    ..\load-tests\.venv\Scripts\python funcional.py
} finally {
    Remove-Item Env:UPS_PASSWORD_A, Env:UPS_PASSWORD_B -ErrorAction SilentlyContinue
}
