@echo off
call "C:\Program Files (x86)\Microsoft Visual Studio\2022\BuildTools\VC\Auxiliary\Build\vcvars64.bat" >nul
set "CUDA_PATH=C:\Program Files\NVIDIA GPU Computing Toolkit\CUDA\v12.5"
set "PATH=%CUDA_PATH%\bin;%PATH%"
cd /d "%~dp0"
.venv\Scripts\python -m pytest -q tests
