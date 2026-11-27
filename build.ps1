<#
    Compila dist\ApagadoAutomatico.exe a partir de src\ApagadoAutomatico.ps1.
    Solo usa herramientas que ya trae Windows (.NET Framework 4 y su compilador csc.exe).

    Uso:  powershell -ExecutionPolicy Bypass -File .\build.ps1
#>
param([string]$Salida = (Join-Path $PSScriptRoot 'dist'))
$ErrorActionPreference = 'Stop'

$csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework64\v4.0.30319\csc.exe'
if (-not (Test-Path $csc)) { $csc = Join-Path $env:WINDIR 'Microsoft.NET\Framework\v4.0.30319\csc.exe' }
if (-not (Test-Path $csc)) { throw 'No se encuentra csc.exe (.NET Framework 4).' }

$sma = Get-ChildItem "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\System.Management.Automation\*\System.Management.Automation.dll" |
    Select-Object -First 1 -ExpandProperty FullName
if (-not $sma) { throw 'No se encuentra System.Management.Automation.dll de Windows PowerShell 5.1.' }

$script = Join-Path $PSScriptRoot 'src\ApagadoAutomatico.ps1'
$cs     = Join-Path $PSScriptRoot 'launcher\Program.cs'
$icono  = Join-Path $PSScriptRoot 'assets\icono.ico'

# 1. Comprobar que el script no tiene errores de sintaxis
$errores = $null
[void][System.Management.Automation.Language.Parser]::ParseFile($script, [ref]$null, [ref]$errores)
if ($errores) {
    $errores | ForEach-Object { Write-Host $_.ToString() -ForegroundColor Red }
    throw 'El script tiene errores de sintaxis.'
}

# 2. Compilar
New-Item -ItemType Directory -Force $Salida | Out-Null
$exe = Join-Path $Salida 'ApagadoAutomatico.exe'
& $csc /nologo /target:winexe /optimize+ /platform:anycpu "/out:$exe" "/win32icon:$icono" `
    "/reference:$sma" /reference:System.Windows.Forms.dll "/resource:$script,ApagadoAutomatico.ps1" $cs
if ($LASTEXITCODE -ne 0) { throw "csc.exe terminó con código $LASTEXITCODE" }

Write-Host "Compilado: $exe" -ForegroundColor Green
