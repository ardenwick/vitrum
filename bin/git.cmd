@echo off
REM Vitrum git wrapper - passthrough shim (URL rewriting removed with the Nexus environment)
REM Remove this wrapper from PATH before calling real git to avoid infinite recursion
setlocal EnableDelayedExpansion
set "mydir=%~dp0"
set "mydir=%mydir:~0,-1%"
set "mydir=%mydir:/=\%"
set "NEWPATH="
for %%P in ("%PATH:;=" "%") do (
    set "_P=%%~P"
    set "_P=!_P:/=\!"
    if "!_P:~-1!"=="\" set "_P=!_P:~0,-1!"
    if /i not "!_P!"=="%mydir%" set "NEWPATH=!NEWPATH!;%%~P"
)
set "PATH=%NEWPATH:~1%"

git %*
