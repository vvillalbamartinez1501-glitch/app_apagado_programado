#Requires -Version 5.1
<#
    Apagado automático por inactividad
    -----------------------------------
    Vigila una o varias carpetas. Cuando dejan de modificarse durante el tiempo
    indicado (por ejemplo, porque la IA ha terminado de trabajar), muestra una
    cuenta atrás y apaga / reinicia / suspende / hiberna el equipo.

    Ejecutar con "Iniciar ApagadoAutomatico.cmd" (doble clic).
#>

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

trap {
    [System.Windows.Forms.MessageBox]::Show("Error inesperado:`n`n$_", 'Apagado automático',
        'OK', 'Error') | Out-Null
    break
}

if (-not ('Win32.Power' -as [type])) {
    Add-Type -Namespace Win32 -Name Power -MemberDefinition @'
[DllImport("kernel32.dll")]
public static extern uint SetThreadExecutionState(uint esFlags);
'@
}

# ---------------------------------------------------------------- Configuración
$ConfigDir  = Join-Path $env:APPDATA 'ApagadoAutomatico'
$ConfigPath = Join-Path $ConfigDir 'config.json'
$LogPath    = Join-Path $ConfigDir 'registro.log'
if (-not (Test-Path $ConfigDir)) { New-Item -ItemType Directory -Path $ConfigDir | Out-Null }

$Acciones = @('Apagar', 'Reiniciar', 'Suspender', 'Hibernar', 'Simulación (solo avisa, no apaga)')

$Defaults = [ordered]@{
    Carpetas            = @()
    InactividadMin      = 15
    MinimoMin           = 5
    MaximoMin           = 240
    AvisoSeg            = 60
    Accion              = 'Apagar'
    Forzar              = $false
    EsperarPrimerCambio = $true
    CancelarSiActividad = $true
    EvitarSuspension    = $true
    Excluir             = '.git;.vs;.idea;node_modules;Library;Temp;obj;bin;Logs;__pycache__;*.tmp;~*'
}

function Get-Config {
    $cfg = [ordered]@{}
    foreach ($k in $Defaults.Keys) { $cfg[$k] = $Defaults[$k] }
    if (Test-Path $ConfigPath) {
        try {
            $j = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
            foreach ($k in @($cfg.Keys)) {
                if ($j.PSObject.Properties.Name -contains $k) { $cfg[$k] = $j.$k }
            }
        } catch { }
    }
    $cfg.Carpetas = @($cfg.Carpetas | Where-Object { $_ })
    return $cfg
}

# ---------------------------------------------------------------- Estado
$script:Running     = $false
$script:Watchers    = New-Object 'System.Collections.Generic.List[System.IO.FileSystemWatcher]'
$script:Excluir     = @()
$script:Start       = Get-Date
$script:LastChange  = Get-Date
$script:ChangeCount = 0
$script:LastPath    = ''
$script:RunCfg      = $null

# ---------------------------------------------------------------- Utilidades
function Write-Log([string]$msg) {
    $line = '[{0:HH:mm:ss}] {1}' -f (Get-Date), $msg
    $txtLog.AppendText($line + [Environment]::NewLine)
    try { Add-Content -Path $LogPath -Value ('{0:yyyy-MM-dd} {1}' -f (Get-Date), $line) -Encoding UTF8 } catch { }
}

function Format-Span([double]$segundos) {
    if ($segundos -lt 0) { $segundos = 0 }
    $ts = [TimeSpan]::FromSeconds([math]::Round($segundos))
    '{0:00}:{1:00}:{2:00}' -f [math]::Floor($ts.TotalHours), $ts.Minutes, $ts.Seconds
}

function Test-Excluido([string]$full, [string]$root) {
    $rel = $full
    if ($full.StartsWith($root, [StringComparison]::OrdinalIgnoreCase)) { $rel = $full.Substring($root.Length) }
    foreach ($seg in $rel.Split([char[]]@('\', '/'), [StringSplitOptions]::RemoveEmptyEntries)) {
        foreach ($pat in $script:Excluir) {
            if ($seg -like $pat) { return $true }
        }
    }
    return $false
}

function New-Control([string]$type, [int]$x, [int]$y, [int]$w, [int]$h, [string]$text = $null) {
    $c = New-Object "System.Windows.Forms.$type"
    $c.Location = New-Object System.Drawing.Point($x, $y)
    $c.Size = New-Object System.Drawing.Size($w, $h)
    if ($text) { $c.Text = $text }
    return $c
}

function New-Numeric([int]$x, [int]$y, [int]$min, [int]$max, [int]$value) {
    $n = New-Control 'NumericUpDown' $x $y 75 24
    $n.Minimum = $min
    $n.Maximum = $max
    $n.Value = [math]::Min($max, [math]::Max($min, [int]$value))
    $n.TextAlign = 'Right'
    return $n
}

function Add-Carpeta([string]$path) {
    $path = $path.TrimEnd('\')
    if ($path.Length -eq 2 -and $path[1] -eq ':') { $path += '\' }
    foreach ($i in $lstCarpetas.Items) { if ($i -ieq $path) { return } }
    [void]$lstCarpetas.Items.Add($path)
}

function Get-UiConfig {
    [pscustomobject]@{
        Carpetas            = @($lstCarpetas.Items | ForEach-Object { [string]$_ })
        InactividadMin      = [int]$numInact.Value
        MinimoMin           = [int]$numMin.Value
        MaximoMin           = [int]$numMax.Value
        AvisoSeg            = [int]$numAviso.Value
        Accion              = [string]$cmbAccion.SelectedItem
        Forzar              = $chkForzar.Checked
        EsperarPrimerCambio = $chkPrimer.Checked
        CancelarSiActividad = $chkCancelAct.Checked
        EvitarSuspension    = $chkSusp.Checked
        Excluir             = $txtExcluir.Text
    }
}

function Save-Config {
    try { Get-UiConfig | ConvertTo-Json | Set-Content -Path $ConfigPath -Encoding UTF8 } catch { }
}

function Get-Verbo([string]$accion) {
    switch -Wildcard ($accion) {
        'Apagar'      { 'apagar el equipo' }
        'Reiniciar'   { 'reiniciar el equipo' }
        'Suspender'   { 'suspender el equipo' }
        'Hibernar'    { 'hibernar el equipo' }
        default       { 'simular el apagado' }
    }
}

# ---------------------------------------------------------------- Ejecución de la acción
function Invoke-Accion([string]$accion, [bool]$forzar) {
    switch -Wildcard ($accion) {
        'Apagar' {
            $a = @('/s', '/t', '0'); if ($forzar) { $a += '/f' }
            & shutdown.exe @a
        }
        'Reiniciar' {
            $a = @('/r', '/t', '0'); if ($forzar) { $a += '/f' }
            & shutdown.exe @a
        }
        'Suspender' {
            [void][System.Windows.Forms.Application]::SetSuspendState([System.Windows.Forms.PowerState]::Suspend, $forzar, $false)
        }
        'Hibernar' {
            & shutdown.exe /h
        }
        default {
            [System.Windows.Forms.MessageBox]::Show(
                "Simulación: en este momento se habría apagado el equipo.`n`nSi todo ha ido como esperabas, cambia la acción a 'Apagar'.",
                'Apagado automático', 'OK', 'Information') | Out-Null
        }
    }
}

# ---------------------------------------------------------------- Ventana de cuenta atrás
function Update-AvisoTexto {
    $script:avLbl.Text = "$($script:avMotivo)`n`nSe va a $(Get-Verbo $script:avAccion) en $($script:avRest) segundos."
    if ($script:avCancelAct) { $script:avLbl.Text += "`nSi se detectan cambios en las carpetas, se cancelará solo." }
}

function Show-Aviso([string]$Motivo, [int]$Segundos, [string]$Accion, [bool]$CancelarSiActividad) {
    $script:avRest      = $Segundos
    $script:avCount     = $script:ChangeCount
    $script:avCancelAct = $CancelarSiActividad
    $script:avAccion    = $Accion
    $script:avMotivo    = $Motivo

    $script:avDlg = New-Object System.Windows.Forms.Form
    $script:avDlg.Text = 'Apagado automático'
    $script:avDlg.ClientSize = New-Object System.Drawing.Size(440, 170)
    $script:avDlg.StartPosition = 'CenterScreen'
    $script:avDlg.FormBorderStyle = 'FixedDialog'
    $script:avDlg.MaximizeBox = $false
    $script:avDlg.MinimizeBox = $false
    $script:avDlg.TopMost = $true
    $script:avDlg.Font = New-Object System.Drawing.Font('Segoe UI', 10)

    $script:avLbl = New-Control 'Label' 15 12 410 100
    $btnYa = New-Control 'Button' 15 120 150 36 'Hacerlo ya'
    $btnYa.DialogResult = 'OK'
    $btnCancel = New-Control 'Button' 275 120 150 36 'Cancelar'
    $btnCancel.DialogResult = 'Cancel'
    $script:avDlg.CancelButton = $btnCancel
    $script:avDlg.Controls.AddRange([System.Windows.Forms.Control[]]@($script:avLbl, $btnYa, $btnCancel))
    Update-AvisoTexto

    $script:avTimer = New-Object System.Windows.Forms.Timer
    $script:avTimer.Interval = 1000
    $script:avTimer.add_Tick({
        $script:avRest--
        if ($script:avCancelAct -and $script:ChangeCount -ne $script:avCount) {
            $script:avTimer.Stop()
            $script:avDlg.DialogResult = [System.Windows.Forms.DialogResult]::Retry
            return
        }
        if ($script:avRest -le 0) {
            $script:avTimer.Stop()
            $script:avDlg.DialogResult = [System.Windows.Forms.DialogResult]::OK
            return
        }
        Update-AvisoTexto
    })
    $script:avDlg.add_Shown({
        $script:avDlg.Activate()
        [System.Media.SystemSounds]::Exclamation.Play()
        $script:avTimer.Start()
    })

    $res = $script:avDlg.ShowDialog()
    $script:avTimer.Stop()
    $script:avTimer.Dispose()
    $script:avDlg.Dispose()
    return $res
}

# ---------------------------------------------------------------- Vigilancia
$onCambio = {
    param($s, $e)
    if (Test-Excluido $e.FullPath $s.Path) { return }
    $script:LastChange = Get-Date
    $script:ChangeCount++
    $script:LastPath = $e.FullPath
}

$onError = {
    param($s, $e)
    # El búfer se desbordó por exceso de cambios: eso también es actividad.
    $script:LastChange = Get-Date
    $script:ChangeCount++
}

function Set-UiRunning([bool]$running) {
    foreach ($c in @($grpCarpetas, $grpTiempos, $grpOpciones, $txtExcluir, $lblExcluir)) { $c.Enabled = -not $running }
    $btnIniciar.Enabled = -not $running
    $btnDetener.Enabled = $running
}

function Start-Vigilancia {
    $cfg = Get-UiConfig
    if ($cfg.Carpetas.Count -eq 0) {
        [System.Windows.Forms.MessageBox]::Show('Añade al menos una carpeta para vigilar.', 'Apagado automático', 'OK', 'Warning') | Out-Null
        return
    }
    foreach ($c in $cfg.Carpetas) {
        if (-not (Test-Path -LiteralPath $c -PathType Container)) {
            [System.Windows.Forms.MessageBox]::Show("La carpeta no existe:`n$c", 'Apagado automático', 'OK', 'Warning') | Out-Null
            return
        }
    }
    if ($cfg.MaximoMin -gt 0 -and $cfg.MaximoMin -lt $cfg.MinimoMin) {
        [System.Windows.Forms.MessageBox]::Show('El tiempo máximo no puede ser menor que el mínimo.', 'Apagado automático', 'OK', 'Warning') | Out-Null
        return
    }
    Save-Config

    $script:Excluir = @($cfg.Excluir.Split(';') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $script:RunCfg = $cfg

    foreach ($c in $cfg.Carpetas) {
        try {
            $w = New-Object System.IO.FileSystemWatcher
            $w.Path = $c
            $w.IncludeSubdirectories = $true
            $w.NotifyFilter = [System.IO.NotifyFilters]'FileName, DirectoryName, LastWrite, Size'
            $w.InternalBufferSize = 65536
            $w.SynchronizingObject = $form
            $w.add_Changed($onCambio)
            $w.add_Created($onCambio)
            $w.add_Deleted($onCambio)
            $w.add_Renamed($onCambio)
            $w.add_Error($onError)
            $w.EnableRaisingEvents = $true
            $script:Watchers.Add($w)
        } catch {
            Write-Log "No se pudo vigilar '$c': $($_.Exception.Message)"
        }
    }
    if ($script:Watchers.Count -eq 0) { Stop-Vigilancia; return }

    $script:Start       = Get-Date
    $script:LastChange  = $script:Start
    $script:ChangeCount = 0
    $script:LastPath    = ''
    $script:Running     = $true

    if ($cfg.EvitarSuspension) {
        # ES_CONTINUOUS | ES_SYSTEM_REQUIRED: impide que Windows se suspenda solo mientras vigila
        [void][Win32.Power]::SetThreadExecutionState([uint32]2147483649)
    }

    Set-UiRunning $true
    Write-Log ("Vigilancia iniciada en {0} carpeta(s). Acción: {1}. Inactividad: {2} min, mínimo: {3} min, máximo: {4}." -f `
        $script:Watchers.Count, $cfg.Accion, $cfg.InactividadMin, $cfg.MinimoMin,
        $(if ($cfg.MaximoMin -gt 0) { "$($cfg.MaximoMin) min" } else { 'sin límite' }))
    Update-Estado
    $timer.Start()
}

function Stop-Vigilancia([string]$motivo = $null) {
    $timer.Stop()
    foreach ($w in $script:Watchers) {
        try { $w.EnableRaisingEvents = $false; $w.Dispose() } catch { }
    }
    $script:Watchers.Clear()
    [void][Win32.Power]::SetThreadExecutionState([uint32]2147483648)  # ES_CONTINUOUS: vuelve a lo normal
    $wasRunning = $script:Running
    $script:Running = $false
    Set-UiRunning $false
    $progreso.Value = 0
    $lblEstado.ForeColor = [System.Drawing.Color]::DimGray
    $lblEstado.Text = 'Detenido.'
    if ($wasRunning -and $motivo) { Write-Log $motivo }
}

function Update-Estado {
    $cfg = $script:RunCfg
    $now = Get-Date
    $elapsed = ($now - $script:Start).TotalSeconds
    $idle = ($now - $script:LastChange).TotalSeconds

    $lblTiempos.Text = "Vigilando desde hace: $(Format-Span $elapsed)     Sin cambios desde hace: $(Format-Span $idle)     Cambios: $($script:ChangeCount)"
    $lblUltimo.Text = if ($script:LastPath) { "Último cambio: $($script:LastPath)" } else { 'Último cambio: (ninguno todavía)' }

    $maxTxt = ''
    if ($cfg.MaximoMin -gt 0) { $maxTxt = "   ·   Límite máximo en $(Format-Span ($cfg.MaximoMin * 60 - $elapsed))" }

    if ($cfg.EsperarPrimerCambio -and $script:ChangeCount -eq 0) {
        $lblEstado.ForeColor = [System.Drawing.Color]::DarkOrange
        $lblEstado.Text = "Esperando a que empiecen los cambios…$maxTxt"
        $progreso.Value = 0
    } else {
        $rest = [math]::Max($cfg.InactividadMin * 60 - $idle, $cfg.MinimoMin * 60 - $elapsed)
        $lblEstado.ForeColor = [System.Drawing.Color]::ForestGreen
        $accTxt = ($cfg.Accion -split ' ')[0].ToLower()
        $lblEstado.Text = "Si no hay cambios: $accTxt en $(Format-Span $rest)$maxTxt"
        $progreso.Value = [int][math]::Min(100, [math]::Max(0, $idle / ($cfg.InactividadMin * 60) * 100))
    }
}

# ---------------------------------------------------------------- Interfaz
$cfg0 = Get-Config

$form = New-Object System.Windows.Forms.Form
$form.Text = 'Apagado automático por inactividad'
$form.ClientSize = New-Object System.Drawing.Size(660, 690)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedSingle'
$form.MaximizeBox = $false
$form.Font = New-Object System.Drawing.Font('Segoe UI', 9)
$form.Icon = [System.Drawing.SystemIcons]::Shield

$tips = New-Object System.Windows.Forms.ToolTip
$tips.AutoPopDelay = 15000

# --- Carpetas
$grpCarpetas = New-Control 'GroupBox' 10 8 640 160 'Carpetas que deben estar editándose'
$lstCarpetas = New-Control 'ListBox' 12 24 500 124
$lstCarpetas.HorizontalScrollbar = $true
$lstCarpetas.SelectionMode = 'MultiExtended'
$lstCarpetas.AllowDrop = $true
$btnAnadir = New-Control 'Button' 522 24 106 30 'Añadir…'
$btnQuitar = New-Control 'Button' 522 60 106 30 'Quitar'
$lblArrastrar = New-Control 'Label' 522 98 110 50 'También puedes arrastrar carpetas a la lista.'
$lblArrastrar.ForeColor = [System.Drawing.Color]::DimGray
$grpCarpetas.Controls.AddRange([System.Windows.Forms.Control[]]@($lstCarpetas, $btnAnadir, $btnQuitar, $lblArrastrar))
foreach ($c in $cfg0.Carpetas) { Add-Carpeta $c }

# --- Tiempos
$grpTiempos = New-Control 'GroupBox' 10 176 315 160 'Tiempos'
$l1 = New-Control 'Label' 12 28 215 20 'Inactividad para apagar (min):'
$numInact = New-Numeric 228 25 1 1440 $cfg0.InactividadMin
$l2 = New-Control 'Label' 12 61 215 20 'Tiempo mínimo (min):'
$numMin = New-Numeric 228 58 0 1440 $cfg0.MinimoMin
$l3 = New-Control 'Label' 12 94 215 20 'Tiempo máximo (min, 0 = sin límite):'
$numMax = New-Numeric 228 91 0 10080 $cfg0.MaximoMin
$l4 = New-Control 'Label' 12 127 215 20 'Cuenta atrás de aviso (seg):'
$numAviso = New-Numeric 228 124 5 600 $cfg0.AvisoSeg
$grpTiempos.Controls.AddRange([System.Windows.Forms.Control[]]@($l1, $numInact, $l2, $numMin, $l3, $numMax, $l4, $numAviso))
$tips.SetToolTip($numInact, 'Minutos seguidos sin ningún cambio en las carpetas para considerar que la IA ha terminado.')
$tips.SetToolTip($l1, $tips.GetToolTip($numInact))
$tips.SetToolTip($numMin, 'Nunca se apagará antes de que pase este tiempo desde que pulsas Iniciar (margen para que la IA arranque).')
$tips.SetToolTip($l2, $tips.GetToolTip($numMin))
$tips.SetToolTip($numMax, 'Pasado este tiempo desde que pulsas Iniciar, se apaga aunque siga habiendo cambios (por si la IA se queda en bucle).')
$tips.SetToolTip($l3, $tips.GetToolTip($numMax))
$tips.SetToolTip($numAviso, 'Segundos de cuenta atrás, con opción a cancelar, antes de ejecutar la acción.')
$tips.SetToolTip($l4, $tips.GetToolTip($numAviso))

# --- Opciones
$grpOpciones = New-Control 'GroupBox' 335 176 315 160 'Opciones'
$lAcc = New-Control 'Label' 12 28 55 20 'Acción:'
$cmbAccion = New-Control 'ComboBox' 70 25 232 24
$cmbAccion.DropDownStyle = 'DropDownList'
foreach ($a in $Acciones) { [void]$cmbAccion.Items.Add($a) }
$cmbAccion.SelectedIndex = [math]::Max(0, [array]::IndexOf($Acciones, [string]$cfg0.Accion))
$chkForzar = New-Control 'CheckBox' 12 56 295 22 'Forzar cierre de programas abiertos'
$chkForzar.Checked = [bool]$cfg0.Forzar
$chkPrimer = New-Control 'CheckBox' 12 79 295 22 'No contar hasta detectar el primer cambio'
$chkPrimer.Checked = [bool]$cfg0.EsperarPrimerCambio
$chkCancelAct = New-Control 'CheckBox' 12 102 295 22 'Cancelar aviso si vuelve a haber cambios'
$chkCancelAct.Checked = [bool]$cfg0.CancelarSiActividad
$chkSusp = New-Control 'CheckBox' 12 125 295 22 'Impedir que Windows se suspenda solo'
$chkSusp.Checked = [bool]$cfg0.EvitarSuspension
$grpOpciones.Controls.AddRange([System.Windows.Forms.Control[]]@($lAcc, $cmbAccion, $chkForzar, $chkPrimer, $chkCancelAct, $chkSusp))
$tips.SetToolTip($chkForzar, 'Cierra los programas sin esperar a que guarden. Puede perderse trabajo no guardado.')
$tips.SetToolTip($chkPrimer, 'El contador de inactividad no empieza hasta que la IA modifique algo por primera vez.')
$tips.SetToolTip($chkCancelAct, 'Si durante la cuenta atrás alguien modifica archivos, se cancela y sigue vigilando.')
$tips.SetToolTip($chkSusp, 'Evita que el equipo entre en suspensión por su cuenta y deje a la IA a medias.')

# --- Exclusiones
$lblExcluir = New-Control 'Label' 10 349 150 20 'Ignorar (separado por ;):'
$txtExcluir = New-Control 'TextBox' 165 346 485 24 $cfg0.Excluir
$tips.SetToolTip($txtExcluir, 'Carpetas o archivos cuyos cambios NO cuentan como actividad. Admite comodines: *.tmp, ~*')
$tips.SetToolTip($lblExcluir, $tips.GetToolTip($txtExcluir))

# --- Botones
$btnIniciar = New-Control 'Button' 10 382 320 40 '▶  Iniciar vigilancia'
$btnIniciar.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
$btnDetener = New-Control 'Button' 340 382 310 40 '■  Detener'
$btnDetener.Font = $btnIniciar.Font
$btnDetener.Enabled = $false

# --- Estado
$grpEstado = New-Control 'GroupBox' 10 432 640 118 'Estado'
$lblEstado = New-Control 'Label' 12 22 616 22 'Detenido.'
$lblEstado.Font = New-Object System.Drawing.Font('Segoe UI', 10, [System.Drawing.FontStyle]::Bold)
$lblEstado.ForeColor = [System.Drawing.Color]::DimGray
$lblTiempos = New-Control 'Label' 12 46 616 20 ''
$lblUltimo = New-Control 'Label' 12 68 616 20 ''
$lblUltimo.AutoEllipsis = $true
$progreso = New-Control 'ProgressBar' 12 90 616 16
$grpEstado.Controls.AddRange([System.Windows.Forms.Control[]]@($lblEstado, $lblTiempos, $lblUltimo, $progreso))
$tips.SetToolTip($progreso, 'Cuánto falta de inactividad para ejecutar la acción.')

# --- Registro
$txtLog = New-Control 'TextBox' 10 558 640 122
$txtLog.Multiline = $true
$txtLog.ReadOnly = $true
$txtLog.ScrollBars = 'Vertical'
$txtLog.BackColor = [System.Drawing.Color]::White
$txtLog.Font = New-Object System.Drawing.Font('Consolas', 9)

$form.Controls.AddRange([System.Windows.Forms.Control[]]@(
    $grpCarpetas, $grpTiempos, $grpOpciones, $lblExcluir, $txtExcluir,
    $btnIniciar, $btnDetener, $grpEstado, $txtLog))

# ---------------------------------------------------------------- Eventos
$btnAnadir.add_Click({
    $dlg = New-Object System.Windows.Forms.FolderBrowserDialog
    $dlg.Description = 'Elige una carpeta que la IA vaya a modificar'
    $dlg.ShowNewFolderButton = $false
    if ($dlg.ShowDialog($form) -eq 'OK') { Add-Carpeta $dlg.SelectedPath }
    $dlg.Dispose()
})

$btnQuitar.add_Click({
    foreach ($i in @($lstCarpetas.SelectedItems)) { $lstCarpetas.Items.Remove($i) }
})

$lstCarpetas.add_KeyDown({
    if ($_.KeyCode -eq 'Delete') { foreach ($i in @($lstCarpetas.SelectedItems)) { $lstCarpetas.Items.Remove($i) } }
})

$lstCarpetas.add_DragEnter({
    if ($_.Data.GetDataPresent([System.Windows.Forms.DataFormats]::FileDrop)) { $_.Effect = 'Copy' }
})

$lstCarpetas.add_DragDrop({
    foreach ($p in $_.Data.GetData([System.Windows.Forms.DataFormats]::FileDrop)) {
        if (Test-Path -LiteralPath $p -PathType Container) { Add-Carpeta $p }
    }
})

$btnIniciar.add_Click({ Start-Vigilancia })
$btnDetener.add_Click({ Stop-Vigilancia 'Vigilancia detenida por el usuario.' })

$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 1000
$timer.add_Tick({
    if (-not $script:Running) { return }
    $cfg = $script:RunCfg
    Update-Estado

    $now = Get-Date
    $elapsedMin = ($now - $script:Start).TotalMinutes
    $idleMin = ($now - $script:LastChange).TotalMinutes
    $armado = (-not $cfg.EsperarPrimerCambio) -or ($script:ChangeCount -gt 0)

    $motivo = $null
    $porMaximo = $false
    if ($cfg.MaximoMin -gt 0 -and $elapsedMin -ge $cfg.MaximoMin) {
        $motivo = "Se ha alcanzado el tiempo máximo de vigilancia ($($cfg.MaximoMin) min)."
        $porMaximo = $true
    } elseif ($armado -and $elapsedMin -ge $cfg.MinimoMin -and $idleMin -ge $cfg.InactividadMin) {
        $motivo = "No ha habido cambios en las carpetas durante $($cfg.InactividadMin) min."
    }
    if (-not $motivo) { return }

    $timer.Stop()
    Write-Log $motivo
    $res = Show-Aviso $motivo $cfg.AvisoSeg $cfg.Accion ($cfg.CancelarSiActividad -and -not $porMaximo)

    if ($res -eq [System.Windows.Forms.DialogResult]::OK) {
        Stop-Vigilancia
        Write-Log "Ejecutando: $($cfg.Accion)."
        Invoke-Accion $cfg.Accion $cfg.Forzar
    } elseif ($res -eq [System.Windows.Forms.DialogResult]::Retry) {
        Write-Log 'Se detectaron cambios durante la cuenta atrás. Se sigue vigilando.'
        $timer.Start()
    } else {
        Stop-Vigilancia 'Cuenta atrás cancelada por el usuario. Vigilancia detenida.'
    }
})

$form.add_FormClosing({
    if ($script:Running) {
        $r = [System.Windows.Forms.MessageBox]::Show(
            "La vigilancia está activa. Si cierras, el equipo NO se apagará.`n`n¿Cerrar de todos modos?",
            'Apagado automático', 'YesNo', 'Question')
        if ($r -ne 'Yes') { $_.Cancel = $true; return }
    }
    Stop-Vigilancia 'Programa cerrado.'
    Save-Config
})

Write-Log "Listo. Configuración en $ConfigPath"
[void]$form.ShowDialog()
$form.Dispose()
