@echo off
cd /d "%~dp0"

rem Arranca como administrador (preciso para "Trocar de sala", que grava em Program Files).
rem O Windows mostra uma vez a janela de confirmacao (UAC): carrega em Sim.
net session >nul 2>&1
if %errorlevel% neq 0 (
  echo A pedir permissoes de administrador...
  powershell -NoProfile -Command "try { Start-Process -FilePath '%~f0' -Verb RunAs -WorkingDirectory '%~dp0' -ErrorAction Stop; exit 0 } catch { exit 1 }"
  if not errorlevel 1 exit /b
  echo Sem permissoes de administrador: o resto funciona, mas "Trocar de sala" nao consegue gravar.
)

powershell -NoProfile -ExecutionPolicy Bypass -File server.ps1
pause
