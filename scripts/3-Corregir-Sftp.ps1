#Requires -Version 5.1
#Requires -RunAsAdministrator
# Se corre en la DMZ en dos casos: si SFTP acepta la llave pero la sesión se cierra con estado 1,
# o después de cambiar la instalación de OpenSSH, porque la ruta de sftp-server.exe es otra.
# En Windows, "internal-sftp" ejecuta sftp-server.exe buscándolo en el PATH. Si OpenSSH no está en el PATH, falla.
# Aquí se pone la ruta completa, con -R para que el servidor rechace cualquier escritura. Con -Deshacer vuelve atrás.
param([switch] $Deshacer)

$ErrorActionPreference = 'Stop'
$archivoSshd = Join-Path $env:ProgramData 'ssh\sshd_config'
$respaldo    = "$archivoSshd.antes-de-ruta-sftp"

if ($Deshacer) {
    if (-not (Test-Path $respaldo)) { throw "No hay nada que deshacer: no existe $respaldo" }
    Copy-Item $respaldo $archivoSshd -Force
    Remove-Item $respaldo
    Restart-Service sshd
    Write-Host 'Deshecho: sshd_config quedó como antes.'
    return
}

# --- Comprobaciones: en esta parte no se cambia nada ---

$servicioSsh = Get-CimInstance Win32_Service -Filter "Name='sshd'"
if (-not $servicioSsh) { throw 'No existe el servicio sshd.' }
$carpetaPrograma = Split-Path (($servicioSsh.PathName -replace '^"([^"]+)".*$', '$1') -replace '(?i)(sshd\.exe).*$', '$1')
$programaSftp    = Join-Path $carpetaPrograma 'sftp-server.exe'

$enPath = [bool](([Environment]::GetEnvironmentVariable('Path', 'Machine') -split ';') |
    Where-Object { $_ -and (Test-Path (Join-Path $_ 'sftp-server.exe') -ErrorAction SilentlyContinue) })
$shell = (Get-ItemProperty 'HKLM:\SOFTWARE\OpenSSH' -ErrorAction SilentlyContinue).DefaultShell

Write-Host "sftp-server.exe   : $programaSftp, existe: $(Test-Path $programaSftp)"
Write-Host "Está en el PATH   : $enPath"
Write-Host "Shell configurado : $(if ($shell) { $shell } else { 'el normal, cmd.exe' })"
& icacls.exe $programaSftp | Write-Host

if (-not (Test-Path $programaSftp)) { throw "Falta $programaSftp. La instalación de OpenSSH está incompleta." }
if ($shell -and $shell -notmatch '(?i)\\cmd\.exe$') {
    throw 'OpenSSH usa un shell distinto de cmd.exe y este arreglo no sirve así. No se cambió nada.'
}

# --- Cambio ---

$configuracion = Get-Content $archivoSshd -Raw
$patron = '(?m)^(\s*ForceCommand\s+)(internal-sftp|"[^"\r\n]*sftp-server\.exe")[^\r\n]*'
# Se cambian todas: si hay una fuera del bloque Match, sshd usa esa y no la del bloque
$veces = [regex]::Matches($configuracion, $patron).Count
if ($veces -eq 0) { throw "sshd_config no tiene ninguna línea ForceCommand de SFTP. No se cambió nada." }

$nueva = $configuracion -replace $patron, ('$1"{0}" -R' -f $programaSftp)
# Sin este corte, una segunda corrida pisaría el respaldo con la configuración ya cambiada
if ($nueva -ceq $configuracion) {
    Write-Host 'sshd_config ya tenía la ruta correcta. No se cambió nada.'
    return
}
Copy-Item $archivoSshd $respaldo -Force
[IO.File]::WriteAllText($archivoSshd, $nueva, [Text.Encoding]::ASCII)

& (Join-Path $carpetaPrograma 'sshd.exe') -t
if ($LASTEXITCODE -ne 0) {
    Copy-Item $respaldo $archivoSshd -Force
    throw 'sshd_config quedó con errores; se restauró el respaldo.'
}
Restart-Service sshd

Select-String $archivoSshd -Pattern '^\s*ForceCommand' | ForEach-Object { Write-Host ("Línea $($_.LineNumber)".PadRight(18) + ": $($_.Line.Trim())") }
Write-Host "Servicio          : $((Get-Service sshd).Status)"
Write-Host 'Listo. Corre otra vez 2-Preparar-LanPortales.ps1 en TESLANEW.'
