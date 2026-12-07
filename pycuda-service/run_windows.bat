@echo off
REM Arranca el servicio PyCUDA en Windows (necesita cl.exe de Visual Studio para que nvcc compile los kernels)
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat"
set "CUDA_PATH=C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v12.5"
set "PATH=%CUDA_PATH%\bin;%PATH%"
cd /d "%~dp0"
if "%PORT%"=="" set PORT=8090
.venv\Scripts\python -m uvicorn app.main:app --host 0.0.0.0 --port %PORT%
