# Copia de imágenes de la DMZ a la red interna

Las tabletas suben fotos a las API de la DMZ. Este proceso las copia cada minuto al servidor interno, TESLANEW, donde las leen los portales.

TESLANEW siempre inicia la conexión. La DMZ no puede conectarse a la red interna, y el usuario que usa la copia solo puede leer.

```
Tableta ──HTTPS──> API (DMZ) ──> F:\Imagenes (DMZ)
                                      ^
                                      │ SFTP, puerto 22, solo lectura
                                      │
                   Tarea de cada minuto en TESLANEW ──> F:\Imagenes ──> portales
```

En este documento, lo que está en MAYÚSCULAS se reemplaza por el valor real. No se guardan aquí IP, huellas, llaves ni contraseñas.

## Qué hay en cada servidor

| Servidor | Elemento | Para qué |
|---|---|---|
| DMZ | OpenSSH Server (`sshd`) | Recibe la conexión SFTP |
| DMZ | Usuario local `lector_imagenes` | Entra solo con llave y solo lee `F:\Imagenes` |
| DMZ | `C:\ProgramData\ssh\sshd_config` | Configuración de SSH |
| DMZ | `C:\ProgramData\ssh\llaves\lector_imagenes` | Llave pública autorizada |
| DMZ | Regla de firewall `SFTP-Imagenes-TESLANEW` | Deja entrar por el 22 solo a TESLANEW |
| TESLANEW | WinSCP | Hace la copia |
| TESLANEW | `E:\Servicios\imagenes\lector.ppk` | Llave privada |
| TESLANEW | `E:\Servicios\imagenes\Copiar-Imagenes.ps1` y `copiar-imagenes.txt` | Lo que ejecuta la tarea. Los genera el script 2 |
| TESLANEW | `E:\Servicios\imagenes\registros` | Hora de la última copia correcta y fallas |
| TESLANEW | Tarea `Copiar imagenes desde la DMZ` | Corre cada minuto con la cuenta LOCAL SERVICE |

`F:\Imagenes` tiene una carpeta por aplicación en los dos servidores: `sga`, `gocu-corte`, `gocu-clandestino` y `gocu-comunitaria`.

## Configuración de SSH

Los scripts dejan estas líneas en `sshd_config`:

```
AllowUsers lector_imagenes

Match User lector_imagenes
    AuthorizedKeysFile __PROGRAMDATA__/ssh/llaves/lector_imagenes
    ChrootDirectory F:\Imagenes
    ForceCommand "RUTA_DE_OPENSSH\sftp-server.exe" -R
    PasswordAuthentication no
    AllowTcpForwarding no
```

- **AllowUsers:** nadie más entra por SSH a ese servidor, tampoco un administrador.
- **ChrootDirectory:** el usuario ve `F:\Imagenes` como si fuera la raíz.
- **ForceCommand:** solo puede usar SFTP. `-R` rechaza cualquier escritura, aparte de los permisos de Windows.
- **Ruta completa:** con `internal-sftp`, OpenSSH para Windows busca `sftp-server.exe` en el PATH. Si no lo encuentra, la sesión se cierra con estado 1.
- **Orden:** sshd usa el primer valor que encuentra. Un `ForceCommand` escrito antes del bloque `Match` se aplica también a este usuario y anula el del bloque.

## Instalación

Requisitos: Windows Server con PowerShell 5.1, OpenSSH Server instalado en la DMZ, WinSCP en TESLANEW y permiso en el firewall de la red para TESLANEW hacia la DMZ por TCP 22. El puerto 22 nunca se publica en internet.

Todo se corre como administrador.

### 1. Crear la llave, en TESLANEW

```powershell
New-Item -ItemType Directory E:\Servicios\imagenes -Force
cd E:\Servicios\imagenes
ssh-keygen -t ed25519 -f lector -N '""' -C 'teslanew-copia-imagenes'
$winscp = (Get-Item 'C:\Program Files*\WinSCP\WinSCP.com').FullName
& $winscp /keygen lector /output=lector.ppk
```

Solo `lector.pub` sale de este servidor.

### 2. Preparar la DMZ

Copiar `1-Preparar-DmzApi.ps1` y `lector.pub` a la misma carpeta:

```powershell
powershell -ExecutionPolicy Bypass -File .\1-Preparar-DmzApi.ps1 -IpServidorPortales IP_DE_TESLANEW
```

Al final debe decir `Listo.`, y en `Entran por el 22` debe salir solo la IP de TESLANEW. Guardar la huella `SHA256:...` para el paso siguiente.

El script agrega la lectura para `lector_imagenes` y no quita ningún permiso de los que ya existen.

### 3. Activar la copia, en TESLANEW

```powershell
powershell -ExecutionPolicy Bypass -File .\2-Preparar-LanPortales.ps1 -IpServidorApi IP_DE_LA_DMZ -HuellaServidor 'SHA256:HUELLA'
```

Comprueba el puerto y la huella, hace una primera copia y crea la tarea. Debe decir `Tarea: funciona, copia cada minuto`.

Después, guardar `lector.ppk` en el gestor de contraseñas y borrar `E:\Servicios\imagenes\lector`, que ya no se usa.

### 4. Probar

Poner una foto `prueba.jpg` en `F:\Imagenes\sga` de la DMZ. En uno o dos minutos debe estar en TESLANEW. Para borrarla, primero en la DMZ y luego en TESLANEW; al revés, la copia la vuelve a traer.

## Cómo funciona la copia

- Toma solo `.jpg`, `.jpeg` y `.png`, y espera 10 segundos antes de copiar una foto para no tomarla a medio subir.
- Copia lo nuevo y lo modificado. No borra nada en ninguno de los dos servidores.
- Va en un solo sentido, de la DMZ a TESLANEW.
- Si una copia tarda más de un minuto, la siguiente espera.

Las fotos no se guardan en la base de datos. `F:\Imagenes` de TESLANEW tiene que estar en el respaldo.

## Revisión

En TESLANEW:

```powershell
Get-Content E:\Servicios\imagenes\registros\ultima-copia-correcta.txt
Get-ScheduledTaskInfo 'Copiar imagenes desde la DMZ' | Select-Object LastRunTime, LastTaskResult
Get-ChildItem E:\Servicios\imagenes\registros\fallas-*.log
```

Si la hora de la última copia tiene más de unos minutos, la copia se detuvo.

En la DMZ, para ver quién puede entrar por el 22:

```powershell
Get-NetFirewallPortFilter -Protocol TCP | Where-Object { $_.LocalPort -contains '22' } | Get-NetFirewallRule |
    Where-Object { $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' } |
    Select-Object DisplayName, Action, @{ n = 'IP'; e = { ($_ | Get-NetFirewallAddressFilter).RemoteAddress } }
```

Ninguna regla debe decir `Any`.

## Problemas conocidos

| Síntoma | Causa | Qué hacer |
|---|---|---|
| `Server sent command exit status 1` al iniciar SFTP | sshd no encuentra `sftp-server.exe` | Correr `3-Corregir-Sftp.ps1` en la DMZ |
| No se llega por el puerto 22 | `sshd` detenido o falta la regla en el firewall de la red | Revisar `Get-Service sshd` en la DMZ y después el firewall |
| WinSCP rechaza la huella | Se reinstaló OpenSSH y cambió la llave del servidor | Confirmar el cambio y correr otra vez el script 2 con la huella nueva |
| Los mensajes salen con letras raras, como `ConexiÃ³n` | El script perdió el BOM al copiarlo | No afecta. Copiar el archivo completo en vez de pegar su texto |
| `Add-WindowsCapability` da `0x80240438` al instalar OpenSSH | El servidor busca el componente en el WSUS y ahí no está | Permitir por política que los componentes opcionales se bajen de Windows Update, o instalar desde el ISO de características opcionales |

El registro de SSH de la DMZ se ve así:

```powershell
Get-WinEvent -LogName OpenSSH/Operational -MaxEvents 25 | Format-Table TimeCreated, Message -Wrap
```

## Agregar otra aplicación

No hace falta correr los scripts otra vez: la copia toma cualquier carpeta nueva de `F:\Imagenes`.

En la DMZ:

```powershell
New-Item -ItemType Directory F:\Imagenes\NOMBRE -Force
icacls F:\Imagenes\NOMBRE /grant "IIS AppPool\POOL_DE_LA_API:(OI)(CI)M"
```

En TESLANEW:

```powershell
New-Item -ItemType Directory F:\Imagenes\NOMBRE -Force
icacls F:\Imagenes\NOMBRE /grant "IIS AppPool\POOL_DEL_PORTAL:(OI)(CI)RX"
```

- No quitar la herencia de la carpeta en la DMZ: de ahí sale la lectura de `lector_imagenes`.
- Para copiar otro tipo de archivo, agregarlo a `filemask` en el script 2 y correrlo otra vez.
- No poner ahí archivos históricos con miles de carpetas. La copia las revisa todas cada minuto.

## Cambiar la llave

Repetir los pasos 1 y 2 de la instalación con una llave nueva y después el 3. El script 1 reemplaza la llave autorizada, así que la anterior deja de servir.

## Volver atrás

| Dónde | Comando | Qué deshace |
|---|---|---|
| TESLANEW | `2-Preparar-LanPortales.ps1 -Deshacer` | Quita la tarea. Las fotos copiadas se quedan |
| DMZ | `3-Corregir-Sftp.ps1 -Deshacer` | Devuelve `sshd_config` a como estaba antes de ese script |
| DMZ | `1-Preparar-DmzApi.ps1 -Deshacer` | Quita el usuario, sus permisos y la regla, y devuelve `sshd_config` y el firewall |

El último devuelve también la regla anterior del puerto 22, que puede aceptar cualquier IP. Si ya no se usa SSH, detener y deshabilitar el servicio `sshd`.

## Cambiar la versión de OpenSSH

Conviene usar el OpenSSH que viene con Windows: recibe parches con el resto del sistema. El de GitHub se publica como versión previa.

Al pasar de uno a otro cambia la ruta de `sftp-server.exe` y la instalación puede crear una regla de firewall abierta. Después del cambio, en la DMZ, correr el script 1, que vuelve a limitar el puerto, y el script 3, que corrige la ruta. Por último, probar con el paso 4.
