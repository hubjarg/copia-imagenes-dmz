#Requires -Version 5.1
#Requires -RunAsAdministrator
# Prepara el servidor de las API (DMZ): deja las imágenes visibles por SFTP, solo para leer y solo desde TESLANEW.
# Sirve con el OpenSSH de Windows y con el instalador de GitHub. Se puede correr varias veces.
# Solo agrega permisos: no quita ninguno de los que ya usan las API. Con -Deshacer vuelve todo como estaba.
param(
    [string] $IpServidorPortales,
    # Si se deja vacía, se busca lector.pub junto a este script
    [string] $RutaLlavePublica,
    [string] $RaizImagenes = 'F:\Imagenes',
    [switch] $Deshacer
)

$ErrorActionPreference = 'Stop'
if (-not $RutaLlavePublica) { $RutaLlavePublica = Join-Path $PSScriptRoot 'lector.pub' }

$usuarioLector = 'lector_imagenes'
$nombreRegla   = 'SFTP-Imagenes-TESLANEW'
$carpetaSsh    = Join-Path $env:ProgramData 'ssh'
$archivoSshd   = Join-Path $carpetaSsh 'sshd_config'
$carpetaLlaves = Join-Path $carpetaSsh 'llaves'
$archivoLlaves = Join-Path $carpetaLlaves $usuarioLector
$respaldoSshd     = "$archivoSshd.respaldo"
$respaldoFirewall = Join-Path $carpetaSsh 'firewall-22.respaldo.xml'

# icacls no lanza excepciones: hay que mirar su código de salida
function Set-Permisos {
    param([string] $Ruta, [string[]] $Argumentos)
    & icacls.exe $Ruta @Argumentos | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "icacls falló en $Ruta" }
}

function Get-ReglasPuerto22 {
    Get-NetFirewallPortFilter -Protocol TCP | Where-Object { $_.LocalPort -contains '22' } | Get-NetFirewallRule |
        Where-Object { $_.Direction -eq 'Inbound' -and $_.Action -eq 'Allow' }
}

# La raíz y las subcarpetas que no heredan de ella: ahí hay que dar o quitar el permiso aparte
function Get-CarpetasConPermisosPropios {
    $RaizImagenes
    Get-ChildItem $RaizImagenes -Directory | Where-Object { (Get-Acl $_.FullName).AreAccessRulesProtected } |
        ForEach-Object { $_.FullName }
}

if ($Deshacer) {
    if (Get-LocalUser -Name $usuarioLector -ErrorAction SilentlyContinue) {
        foreach ($carpeta in Get-CarpetasConPermisosPropios) {
            Set-Permisos $carpeta @('/remove:g', $usuarioLector)
        }
    }
    if (Test-Path $respaldoSshd) {
        Copy-Item $respaldoSshd $archivoSshd -Force
        Remove-Item $respaldoSshd
    }
    if (Test-Path $respaldoFirewall) {
        foreach ($regla in @(Import-Clixml $respaldoFirewall)) {
            Set-NetFirewallRule -Name $regla.Nombre -RemoteAddress $regla.Ips
        }
        Remove-Item $respaldoFirewall
    }
    Remove-NetFirewallRule -Name $nombreRegla -ErrorAction SilentlyContinue
    Remove-Item $archivoLlaves -Force -ErrorAction SilentlyContinue
    Remove-LocalUser -Name $usuarioLector -ErrorAction SilentlyContinue
    Restart-Service sshd
    Write-Host 'Deshecho: permisos, usuario, sshd_config y firewall quedaron como antes del script.'
    Write-Warning 'El puerto 22 volvió a su regla anterior. Si nadie lo usa, detén el servicio sshd.'
    return
}

# --- Comprobaciones: en esta parte no se cambia nada ---

if ($IpServidorPortales -notmatch '^(\d{1,3}\.){3}\d{1,3}$') {
    throw "Escribe la IP de TESLANEW en -IpServidorPortales. Llegó: $IpServidorPortales"
}

$servicioSsh = Get-CimInstance Win32_Service -Filter "Name='sshd'"
if (-not $servicioSsh) { throw 'OpenSSH no está instalado en este servidor: no existe el servicio sshd.' }

# El de Windows vive en System32\OpenSSH y el de GitHub en Program Files\OpenSSH
$carpetaPrograma = Split-Path (($servicioSsh.PathName -replace '^"([^"]+)".*$', '$1') -replace '(?i)(sshd\.exe).*$', '$1')
$programaSshd    = Join-Path $carpetaPrograma 'sshd.exe'
$programaKeygen  = Join-Path $carpetaPrograma 'ssh-keygen.exe'
foreach ($programa in $programaSshd, $programaKeygen, (Join-Path $carpetaPrograma 'sftp-server.exe')) {
    if (-not (Test-Path $programa)) { throw "No existe $programa" }
}

if (-not (Test-Path $RutaLlavePublica)) {
    throw "Falta la llave pública: $RutaLlavePublica. Copia ahí el archivo lector.pub de E:\Servicios\imagenes en TESLANEW."
}
$lineasLlave = @(Get-Content $RutaLlavePublica | Where-Object { $_.Trim() })
if ($lineasLlave.Count -ne 1 -or $lineasLlave[0] -notmatch '^ssh-ed25519 AAAA\S+') {
    throw "$RutaLlavePublica debe tener una sola línea que empiece con ssh-ed25519."
}

$unidadImagenes = Split-Path $RaizImagenes -Qualifier
if (-not (Test-Path "$unidadImagenes\")) { throw "Este servidor no tiene la unidad $unidadImagenes" }

# --- Firewall ---

# La regla del instalador acepta cualquier IP. Se limita esa y cualquier otra que abra el 22.
$reglasPuerto22 = @(Get-ReglasPuerto22)
if (-not (Test-Path $respaldoFirewall)) {
    $reglasPuerto22 | Where-Object { $_.Name -ne $nombreRegla } | ForEach-Object {
        [pscustomobject]@{ Nombre = $_.Name; Ips = @(($_ | Get-NetFirewallAddressFilter).RemoteAddress) }
    } | Export-Clixml $respaldoFirewall
}
foreach ($regla in $reglasPuerto22) {
    Set-NetFirewallRule -Name $regla.Name -RemoteAddress $IpServidorPortales
}

# La del instalador de GitHub solo vale en redes privadas; esta vale en cualquier perfil
if (-not (Get-NetFirewallRule -Name $nombreRegla -ErrorAction SilentlyContinue)) {
    New-NetFirewallRule -Name $nombreRegla -DisplayName 'SFTP de imágenes desde TESLANEW' `
        -Direction Inbound -Protocol TCP -LocalPort 22 -RemoteAddress $IpServidorPortales -Action Allow | Out-Null
}

# --- Usuario, permisos y llave ---

# El primer arranque genera sshd_config y las llaves del servidor
Set-Service sshd -StartupType Automatic
Start-Service sshd

if (-not (Get-LocalUser -Name $usuarioLector -ErrorAction SilentlyContinue)) {
    # Nadie necesita conocer esta contraseña: el usuario solo entra con llave
    $bytesAleatorios = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytesAleatorios)
    $contrasena = ConvertTo-SecureString ('Aa1!' + [Convert]::ToBase64String($bytesAleatorios)) -AsPlainText -Force
    New-LocalUser -Name $usuarioLector -Password $contrasena -PasswordNeverExpires `
        -Description 'Lectura de imagenes por SFTP desde la LAN' | Out-Null
}

if (-not (Test-Path $RaizImagenes)) { New-Item -ItemType Directory $RaizImagenes | Out-Null }
foreach ($carpeta in Get-CarpetasConPermisosPropios) {
    Set-Permisos $carpeta @('/grant', "${usuarioLector}:(OI)(CI)RX")
}

New-Item -ItemType Directory $carpetaLlaves -Force | Out-Null
Set-Content $archivoLlaves $lineasLlave[0].Trim() -Encoding Ascii
# S-1-5-32-544 es Administradores y S-1-5-18 es SYSTEM. El SID sirve con Windows en español o en inglés.
Set-Permisos $archivoLlaves @('/inheritance:r', '/grant',
    '*S-1-5-32-544:F', '*S-1-5-18:F', "${usuarioLector}:R")

# --- Configuración de SSH ---

$configuracionActual = Get-Content $archivoSshd -Raw
if ($configuracionActual -notmatch $usuarioLector) {
    Copy-Item $archivoSshd $respaldoSshd -Force

    # internal-sftp busca sftp-server.exe en el PATH y puede fallar; con la ruta completa no. -R rechaza escrituras.
    # AllowUsers va al inicio porque lo que se escribe después de un Match solo vale para ese Match
    $configuracionNueva = @"
AllowUsers $usuarioLector

$configuracionActual

Match User $usuarioLector
    AuthorizedKeysFile __PROGRAMDATA__/ssh/llaves/$usuarioLector
    ChrootDirectory $RaizImagenes
    ForceCommand "$carpetaPrograma\sftp-server.exe" -R
    PasswordAuthentication no
    AllowTcpForwarding no
"@
    Set-Content $archivoSshd $configuracionNueva -Encoding Ascii

    & $programaSshd -t
    if ($LASTEXITCODE -ne 0) {
        Copy-Item $respaldoSshd $archivoSshd -Force
        throw 'sshd_config quedó con errores; se restauró el respaldo.'
    }
}

Restart-Service sshd

# --- Resumen ---

$versionSshd = (Get-Item $programaSshd).VersionInfo.ProductVersion
$ipsPermitidas = Get-ReglasPuerto22 | Where-Object { $_.Enabled -eq 'True' } |
    ForEach-Object { ($_ | Get-NetFirewallAddressFilter).RemoteAddress } | Select-Object -Unique
$perfilesApagados = @(Get-NetFirewallProfile -PolicyStore ActiveStore | Where-Object { $_.Enabled -ne 'True' })

Write-Host ''
Write-Host "OpenSSH            : $versionSshd en $carpetaPrograma"
Write-Host "Servicio           : $((Get-Service sshd).Status)"
Write-Host "Entran por el 22   : $($ipsPermitidas -join ', ')"
Write-Host "Usuario            : $usuarioLector, solo lectura en $RaizImagenes"
Write-Host "Carpetas           : $((Get-ChildItem $RaizImagenes -Directory).Name -join ', ')"
Write-Host 'Huella del servidor:'
& $programaKeygen -lf (Join-Path $carpetaSsh 'ssh_host_ed25519_key.pub')
if ($perfilesApagados) {
    Write-Warning "El firewall de Windows está apagado en: $($perfilesApagados.Name -join ', '). Ahí el límite de IP no se aplica."
}
Write-Host 'Listo.'
