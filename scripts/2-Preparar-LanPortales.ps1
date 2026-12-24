#Requires -Version 5.1
#Requires -RunAsAdministrator
# Se corre en TESLANEW, con WinSCP instalado y la llave lector.ppk en la carpeta del servicio.
# Prueba la conexión con la DMZ, copia las fotos una vez y deja la tarea que lo repite cada minuto.
# Se puede correr varias veces. Con -Deshacer quita la tarea; las fotos copiadas se quedan.
param(
    [string] $IpServidorApi,
    # La que muestra el script de la DMZ al terminar: SHA256:...
    [string] $HuellaServidor,
    [string] $RaizImagenes    = 'F:\Imagenes',
    [string] $CarpetaServicio = 'E:\Servicios\imagenes',
    [switch] $Deshacer
)

$ErrorActionPreference = 'Stop'
$nombreTarea      = 'Copiar imagenes desde la DMZ'
$rutaLlave        = Join-Path $CarpetaServicio 'lector.ppk'
$rutaGuion        = Join-Path $CarpetaServicio 'copiar-imagenes.txt'
$rutaCopiador     = Join-Path $CarpetaServicio 'Copiar-Imagenes.ps1'
$carpetaRegistros = Join-Path $CarpetaServicio 'registros'

if ($Deshacer) {
    Unregister-ScheduledTask -TaskName $nombreTarea -Confirm:$false -ErrorAction SilentlyContinue
    Write-Host 'La tarea quedó eliminada. Las fotos ya copiadas siguen en su sitio.'
    return
}

# icacls no lanza excepciones: hay que mirar su código de salida
function Set-Permisos {
    param([string] $Ruta, [string[]] $Argumentos)
    & icacls.exe $Ruta @Argumentos | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls falló en $Ruta" }
}

# --- Comprobaciones: en esta parte no se cambia nada ---

if ($IpServidorApi -notmatch '^(\d{1,3}\.){3}\d{1,3}$') {
    throw "Escribe la IP del servidor de la DMZ en -IpServidorApi. Llegó: $IpServidorApi"
}
if ($HuellaServidor -notmatch '^SHA256:([A-Za-z0-9+/]{43})=?$') {
    throw 'En -HuellaServidor va la huella que mostró el script de la DMZ, desde SHA256: y sin lo que sigue después del espacio.'
}
# WinSCP usa otro formato para la misma huella: tipo de llave, 255 bits y el valor sin el prefijo SHA256
$huellaWinScp = "ssh-ed25519 255 $($Matches[1])"

$rutaWinScp = "${env:ProgramFiles(x86)}\WinSCP\WinSCP.com", "$env:ProgramFiles\WinSCP\WinSCP.com" |
    Where-Object { Test-Path $_ } | Select-Object -First 1
if (-not $rutaWinScp)            { throw 'No se encontró WinSCP en Archivos de programa.' }
if (-not (Test-Path $rutaLlave)) { throw "Falta la llave privada: $rutaLlave" }

if (-not (Test-NetConnection $IpServidorApi -Port 22 -WarningAction SilentlyContinue).TcpTestSucceeded) {
    throw "No se llega a $IpServidorApi por el puerto 22. Si el script de la DMZ terminó en Listo, falta la regla en el firewall de la red."
}

# --- Copiador ---

New-Item -ItemType Directory $RaizImagenes, $carpetaRegistros -Force | Out-Null

# Se esperan 10 segundos antes de copiar una foto, para no tomarla a medio subir
@"
option batch abort
option confirm off
open sftp://lector_imagenes@$IpServidorApi/ -privatekey="$rutaLlave" -hostkey="$huellaWinScp"
synchronize local -filemask="*.jpg<10S; *.jpeg<10S; *.png<10S" "$RaizImagenes" "/"
exit
"@ | Set-Content $rutaGuion -Encoding Ascii

@"
`$salida = & '$rutaWinScp' /ini=nul '/script=$rutaGuion'
if (`$LASTEXITCODE -ne 0) {
    `$registro = Join-Path '$carpetaRegistros' ('fallas-' + (Get-Date -Format 'yyyy-MM') + '.log')
    Add-Content `$registro (Get-Date -Format 's')
    Add-Content `$registro `$salida
    exit 1
}
# Si esta hora se atrasa, la copia se detuvo
Set-Content (Join-Path '$carpetaRegistros' 'ultima-copia-correcta.txt') (Get-Date -Format 's')
"@ | Set-Content $rutaCopiador -Encoding Ascii

# S-1-5-32-544 es Administradores, S-1-5-18 es SYSTEM y S-1-5-19 es LOCAL SERVICE, la cuenta de la tarea:
# tiene pocos privilegios y no hay contraseña que guardar ni renovar
Set-Permisos $CarpetaServicio @('/inheritance:r', '/grant',
    '*S-1-5-32-544:(OI)(CI)F', '*S-1-5-18:(OI)(CI)F', '*S-1-5-19:(OI)(CI)RX')
Set-Permisos $rutaLlave @('/reset')
Set-Permisos $carpetaRegistros @('/grant', '*S-1-5-19:(OI)(CI)M')
Set-Permisos $RaizImagenes @('/grant', '*S-1-5-19:(OI)(CI)M')

# --- Primera copia, a la vista ---

$fotosAntes = @(Get-ChildItem $RaizImagenes -Recurse -File).Count
Write-Host 'Primera copia, puede tardar unos minutos...'
$salidaWinScp = & $rutaWinScp /ini=nul "/script=$rutaGuion"
if ($LASTEXITCODE -ne 0) {
    $salidaWinScp | Write-Host
    throw 'La primera copia falló. No se creó la tarea.'
}
$fotosDespues = @(Get-ChildItem $RaizImagenes -Recurse -File).Count

# --- Tarea de cada minuto ---

$accion = New-ScheduledTaskAction -Execute 'powershell.exe' `
    -Argument "-NoProfile -ExecutionPolicy Bypass -File `"$rutaCopiador`""
$disparador = New-ScheduledTaskTrigger -Once -At (Get-Date).AddMinutes(1) -RepetitionInterval (New-TimeSpan -Minutes 1)
$identidad = New-ScheduledTaskPrincipal -UserId 'S-1-5-19' -LogonType ServiceAccount
# IgnoreNew: si una copia tarda más de un minuto, la siguiente espera su turno
$opciones = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -StartWhenAvailable `
    -ExecutionTimeLimit (New-TimeSpan -Hours 1)

Register-ScheduledTask -TaskName $nombreTarea -Action $accion -Trigger $disparador `
    -Principal $identidad -Settings $opciones -Force | Out-Null

# La primera copia corrió con tu usuario; la tarea usa otra cuenta y hay que verla funcionar aparte
$inicio = Get-Date
$archivoUltima = Join-Path $carpetaRegistros 'ultima-copia-correcta.txt'
Start-ScheduledTask -TaskName $nombreTarea
$tareaFunciona = $false
for ($intento = 0; $intento -lt 45 -and -not $tareaFunciona; $intento++) {
    Start-Sleep -Seconds 2
    $tareaFunciona = (Test-Path $archivoUltima) -and (Get-Item $archivoUltima).LastWriteTime -ge $inicio
}

Write-Host ''
Write-Host "Conexión con la DMZ : correcta, huella comprobada"
Write-Host "Fotos nuevas        : $($fotosDespues - $fotosAntes) (total $fotosDespues)"
if ($tareaFunciona) {
    Write-Host 'Tarea               : funciona, copia cada minuto'
    Write-Host 'Listo.'
}
else {
    Write-Warning "La tarea se creó, pero no terminó una copia en 90 segundos. Revisa $carpetaRegistros"
}
