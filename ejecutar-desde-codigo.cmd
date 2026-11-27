@echo off
rem Ejecuta la app directamente desde el codigo fuente (sin compilar), util mientras desarrollas.
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -STA -WindowStyle Hidden -File "%~dp0src\ApagadoAutomatico.ps1"
