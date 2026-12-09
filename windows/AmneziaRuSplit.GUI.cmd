@echo off
rem Amnezia RU Split - GUI launcher. The GUI self-elevates via UAC.
setlocal
set "GUI=%~dp0AmneziaRuSplit.GUI.ps1"
start "" powershell.exe -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File "%GUI%" %*
