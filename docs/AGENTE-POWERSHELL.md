# Agente de diagnóstico PowerShell

Primera versión (0.1.0) del agente de KERASS, correspondiente a la **fase 1** de la [hoja de ruta](VISION.md#3-desarrollo-progresivo). Lee el estado de un equipo Windows, detecta problemas mediante reglas y guarda un informe JSON.

**El diagnóstico funciona solo en local:** no envía el informe, no repara nada y no necesita permisos de administrador ni instalar dependencias. Aparte, y solo si una persona lo pide, el equipo se puede [dar de alta](#alta-en-el-servicio-central) en el servicio central y [enviarle informes](#envío-de-informes) con otra orden.

> **Los informes reales siguen sin autorizarse.** El envío solo se ha probado con informes ficticios.

| Estado | Detalle |
|---|---|
| Pruebas automáticas | En el equipo de desarrollo, [263 correctas](#pruebas-de-la-ejecución-automática-bloque-10b) en PowerShell 5.1.19041.6456 y en la 7.6.6. En el laboratorio, con la 7.6.6: [124 correctas y 1 omitida](#pruebas-automáticas-finales-de-la-fase-2), al cerrar la fase 2, y [226 correctas y 2 omitidas](#validación-del-envío-en-powershell-7), de las 228 que había en la entrega 9. Las nuevas no se han ejecutado en el laboratorio |
| [Alta en el servicio central](#alta-en-el-servicio-central) | Validada en PowerShell 5.1, contra la API real, y en PowerShell 7.6.6, [contra una API imitada](#validación-del-alta-en-powershell-7) y [contra la API real](#compatibilidad-con-powershell-766-bloques-10a-y-10b) con una base desechable |
| [Envío de informes](#envío-de-informes) | Validado con informes ficticios: en PowerShell 5.1, contra la API real con una base desechable y [contra el KERASS real](#validación-contra-el-kerass-real); en PowerShell 7.6.6, [contra una API imitada](#validación-del-envío-en-powershell-7) y [contra la API real con una base desechable](#compatibilidad-con-powershell-766-bloques-10a-y-10b), **no contra el KERASS real** |
| [Ejecución automática](#ejecución-automática) | Implementada y [probada en PowerShell 5.1 y 7.6.6](#compatibilidad-con-powershell-766-bloques-10a-y-10b) con informes ficticios. **No está instalada en ningún equipo** |
| Ejecución real en el [laboratorio](#validación-en-el-laboratorio-fase-2) | Windows 10 Enterprise Evaluation 22H2, con Windows PowerShell 5.1 y PowerShell 7.6.6 |
| Todavía no validado | Windows 11, [aplazado](architecture/DECISIONS.md#d-32-validación-en-windows-11-aplazada) por requisitos de hardware |
| Fase 1 | Cerrada documentalmente |
| Fase 2 | [Cerrada documentalmente](architecture/DECISIONS.md#d-33-cierre-documental-de-la-fase-2), con [limitaciones pendientes](#qué-está-validado-simulado-y-pendiente) |

## Cómo ejecutarlo

Desde la carpeta del repositorio, en una consola de PowerShell normal:

```powershell
.\agent\Invoke-KerassAgent.ps1
```

Tarda unos 10 segundos. Muestra un resumen y guarda el informe en `%LOCALAPPDATA%\KERASS\reports`, fuera del repositorio para no subirlo a GitHub por accidente.

Si Windows bloquea los scripts, se puede permitir solo para esa ejecución:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\agent\Invoke-KerassAgent.ps1
```

| Parámetro | Uso |
|---|---|
| `-ConfigPath` | Usar otro archivo de configuración |
| `-DataDirectory` | Guardar la identidad y los informes en otra carpeta |
| `-Queue` | Dejar además una copia en la [cola de envío](#envío-de-informes). Tampoco así usa la red |

Sin `-Queue`, el diagnóstico solo guarda el informe en `reports` y no crea ninguna cola.

El código de salida es `0` si el agente funcionó, aunque encuentre problemas, y `1` si no pudo completar el informe.

## Alta en el servicio central

> Bloque 4D, implementado y validado el 25 de diciembre de 2026 ([D-49](architecture/DECISIONS.md#d-49-alta-y-credencial-en-el-agente)). El alta da al equipo una identidad en KERASS. **No envía informes.**

### Cómo dar de alta un equipo

Hace falta el [servicio central](SERVIDOR.md) en marcha y que Windows [confíe en su certificado](SERVIDOR.md#confianza-en-windows). Las órdenes se ejecutan desde la carpeta del repositorio.

1. **Crear la ficha y emitir un código,** con la [herramienta de administración](SERVIDOR.md#herramienta-de-administración). El código sirve una vez y dura 15 minutos:

   ```powershell
   docker compose -f deploy/compose.yaml run --rm admin device create --organization <id> --alias "Puesto 1"
   docker compose -f deploy/compose.yaml run --rm admin device enroll --organization <id> --device <id>
   ```

2. **Dar de alta,** con la misma cuenta de Windows que usará el agente. El código se pega cuando lo pide y no se ve en pantalla:

   ```powershell
   powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\agent\Register-KerassAgent.ps1
   ```

3. **Comprobar** que aparece «Equipo dado de alta», y cerrar la ventana donde se mostró el código.

| Parámetro | Uso |
|---|---|
| `-Server` | Otra dirección, siempre con `https`. Por defecto, `https://127.0.0.1:5443` |
| `-DataDirectory` | Otra carpeta de datos. Debe ser la misma que use el diagnóstico |
| `-Replace` | Sustituir un alta guardada. El servidor anula la credencial anterior |
| `-CodePath` | Un archivo con el código, para una cuenta sin pantalla. Se borra al leerlo, antes de enviar nada. Se rechaza si podían leerlo todos los usuarios |
| `-Code` | El código, como `SecureString`. Pensado para las pruebas: lo recomendable es dejar que lo pida |

El código de salida es `0` si se completa el alta y `1` si no.

Para retirar el acceso, `device revoke` en la herramienta de administración. Tiene efecto en la siguiente petición. El archivo del equipo no se borra, pero deja de servir.

### Qué ocurre

1. Comprueba que no hay otra alta, que no hay otra ejecución en curso y que puede guardar la credencial. Todo eso, **antes de pedir el código**.
2. Envía al servidor el código y el identificador aleatorio de la instalación. Nada más.
3. Recibe la credencial, la guarda cifrada y comprueba que puede leerla.

Hace un solo intento. La conexión usa TLS 1.2, valida siempre el certificado, no sigue redirecciones, no usa proxy y abandona una respuesta demasiado grande o lenta.

### Cómo se protege la credencial

- **Cifrada con DPAPI,** el cifrado propio de Windows: solo la misma cuenta, en el mismo equipo, puede descifrarla.
- **Permisos:** solo esa cuenta puede abrir el archivo `credential.key`, que está en la carpeta de datos.
- **Sustitución segura:** la nueva se escribe aparte y reemplaza a la anterior al final. Si algo falla antes, la anterior se conserva.
- **Sin rastro:** ni el código ni la credencial aparecen en mensajes o errores.

**Qué no evita.** Un programa que se ejecute con la misma cuenta puede descifrarla, y un administrador podría llegar a obtenerla. Una credencial robada sirve desde otro equipo hasta que se revoque.

### Si algo falla

| Mensaje | Qué hacer |
|---|---|
| El servidor no admite el código | Está usado, cancelado o caducado. Pedir otro para la misma ficha |
| No se puede conectar, o Windows no confía en el certificado | El código no se ha enviado. Arreglarlo y repetir con el mismo |
| No se sabe si el código se ha gastado | Repetir con el mismo. Si se rechaza, pedir otro para la misma ficha |
| Ya tiene un alta guardada | Usar `-Replace` con un código nuevo, solo si se quiere sustituir |
| La instalación ya pertenece a otra ficha | Pedir el código para esa ficha |
| La credencial está dañada, o es de otra cuenta o equipo | Repetir el alta con `-Replace` |

## Envío de informes

> Entrega 9, implementada y validada el 25 de diciembre de 2026 en PowerShell 5.1 y 7.6.6 ([D-50](architecture/DECISIONS.md#d-50-cola-y-envío-de-informes)). Aquí se describe el envío **manual**; el [automático](#ejecución-automática) está preparado, pero no instalado. **No enviar informes reales:** todavía no están autorizados.

### Cómo se envía

Hace falta un [alta](#alta-en-el-servicio-central). Son dos órdenes separadas, con la misma cuenta de Windows y la misma carpeta de datos:

```powershell
.\agent\Invoke-KerassAgent.ps1 -Queue
.\agent\Send-KerassReport.ps1
```

1. **`Invoke-KerassAgent.ps1 -Queue`** hace el diagnóstico, guarda el informe en `reports` y deja una copia idéntica en `queue`. No se conecta a nada.
2. **`Send-KerassReport.ps1`** hace una ronda: envía lo que hay en `queue` y termina. Sin alta, no se conecta.

Solo se envía lo que entró con `-Queue`. Los informes que ya estaban en `reports` nunca se envían solos.

| Parámetro de `Send-KerassReport.ps1` | Uso |
|---|---|
| `-DataDirectory` | Otra carpeta de datos. Debe ser la misma que usen el diagnóstico y el alta |
| `-Now` | Intentarlo sin esperar a que termine la pausa tras un fallo |
| `-Summary` | Añadir una línea final con cifras. La usa la ejecución automática |

El código de salida es `0` si no hubo problemas, también cuando no hay nada que enviar o todavía toca esperar. Es `1` si algo no se pudo entregar o se apartó.

### La cola

| En la carpeta de datos | Qué contiene |
|---|---|
| `queue` | Copias pendientes de enviar |
| `rejected` | Copias apartadas. El motivo está en el nombre, como `report_invalid` |
| `queue-state.json` | Hora del próximo intento, fallos seguidos, total descartado y dirección del servidor. Sin secretos |

- **Caduca a las 24 horas.** El servidor toma por actual un informe de más de 25, y podría abrir o cerrar incidencias por error. También se retira uno con fecha futura, porque el reloj ha cambiado.
- **Ocupa 50 MB como máximo.** Si no caben todos, se quitan los más antiguos.
- **Quitar un informe de la cola no lo borra del equipo:** el original sigue en `reports`. El total descartado se indica en el campo `dropped_reports` de los informes siguientes.
- **Orden:** primero el más reciente. Los atrasados completan el historial, pero no cambian el estado actual ni abren incidencias. Por eso, una avería que aparece y desaparece sin conexión no abre ninguna.
- **Por ronda:** 50 informes o 2 minutos como máximo.
- **Cambio de servidor:** si un alta nueva apunta a otra dirección, lo pendiente se aparta para no enviarlo allí.

### Qué ocurre con cada respuesta

| Respuesta | Qué hace el agente |
|---|---|
| 202, guardado o ya recibido | Lo quita de la cola |
| Sin conexión, sin respuesta, 408, 429, 5xx o cuerpo incompleto | Lo conserva y lo intenta más tarde |
| 401 o 403 | Lo conserva, espera 30 minutos y pide revisar el alta |
| 400, 409, 413, 415 o 422, con el código propio de KERASS | Lo aparta en `rejected` y sigue con el siguiente |
| Certificado no válido | No envía nada y conserva la cola |
| Una redirección o cualquier otra respuesta que no sea de KERASS | Lo conserva y se detiene |

- **Un fallo temporal nunca aparta un informe,** por muchas veces que se repita. Solo sale de la cola por caducidad o por espacio.
- **Un informe problemático no bloquea a los demás:** ante un 500, o un 503 porque la validación no termina, se prueba el siguiente. Tres seguidos terminan la ronda.
- **Esperas:** 5, 10, 20 y 30 minutos, más hasta uno al azar. Si el servidor pide más con `Retry-After`, se respeta, con un máximo de una hora. Con el envío manual nadie lo repite solo: la espera evita insistir demasiado pronto.
- **Sin duplicados:** se envían siempre los mismos bytes, así que el servidor reconoce un informe repetido aunque se perdiera su respuesta.

### Seguridad del envío

- **Autenticación:** usa la credencial del equipo, [cifrada con DPAPI](#cómo-se-protege-la-credencial). Solo la descifra para la petición y no aparece en mensajes ni errores. Un rechazo no la borra ni repite el alta.
- **TLS:** las mismas reglas que el alta: TLS 1.2, certificado siempre validado, sin redirecciones ni proxy, y con límites de tiempo y tamaño.
- **Antes de enviar** comprueba que el archivo es un informe de esta instalación y que no supera 256 KiB.
- **Un solo módulo usa la red,** `Kerass.Server.psm1`, y el diagnóstico no lo carga. Una prueba lo comprueba.

**Qué no evita.** Otro programa de la misma cuenta podría leer la credencial o alterar la cola.

## Ejecución automática

> Bloque 10B, implementado y probado con informes ficticios el 25 de diciembre de 2026 ([D-55](architecture/DECISIONS.md#d-55-estado-mantenimiento-programado-y-agente-desatendido)). **No está instalada en ningún equipo.** Instalarla en uno real enviaría informes reales, que siguen sin autorizarse.

### Una ronda

`Invoke-KerassRound.ps1` hace, sin preguntar nada:

1. **Diagnóstico,** con un máximo de 2 minutos. Si hay un alta, deja el informe en la cola.
2. **Envío** de la cola, con un máximo de 2 minutos y medio. Aunque falle el diagnóstico, intenta enviar lo pendiente.
3. **Limpieza** de informes antiguos.
4. **Una línea en `agent.log`,** como esta: `2026-12-25T10:00:00Z ronda correcta diagnostico=correcto envio=none enviados=1 apartados=0 pendientes=0 borrados=0 segundos=9`.

Usa los mismos scripts que se ejecutan a mano. **Sin alta no usa la cola ni el servidor.** Termina con `0` si todo va bien, `1` si algo falla y `3` si ya había otra ronda en marcha.

**El registro** solo admite fechas, cifras y palabras de una lista de caracteres cerrada: no caben rutas, nombres, códigos ni credenciales. Al llegar a 1 MB empieza otro y conserva el anterior.

**La limpieza** borra los informes de `reports` de más de 7 días y los de `rejected` de más de 30. Nunca borra:

- nada de la cola, ni un informe que siga en ella;
- el informe más reciente;
- un archivo cuyo nombre no sea exactamente el de un informe, o cuya antigüedad no confirmen a la vez el nombre y la fecha del archivo;
- nada dentro de una carpeta que en realidad sea un enlace.

### Instalación futura

`Install-KerassAgent.ps1` **sin opciones solo valida:** muestra lo que haría y lo que lo impide, sin cambiar nada.

```powershell
.\agent\Install-KerassAgent.ps1
```

| Aspecto | Valor |
|---|---|
| Programa | `C:\Program Files\KERASS\Agent`. Solo lo pueden modificar los administradores |
| Datos | `C:\ProgramData\KERASS\Agent`. Solo para el sistema, los administradores y `LocalService` |
| Tarea | `\KERASS\Agente`, cada 5 minutos, nunca dos a la vez y con un máximo de 6 minutos |
| Cuenta | `LocalService`: pocos permisos y sin contraseña. **No debe tener acceso a Docker** |

Con una consola de administrador, y pidiendo confirmación:

| Orden | Qué hace |
|---|---|
| `-Action Install` | Copia una lista cerrada de archivos, protege la carpeta de datos y crea la tarea **desactivada** |
| `-Action Enroll -Server <dirección>` | Pide el código sin mostrarlo, da de alta el equipo con `LocalService` y activa la tarea |
| `-Action Uninstall` | Retira la tarea y el programa. Conserva los datos y la credencial |

- **Por qué el alta la hace `LocalService`:** DPAPI cifra la credencial para una cuenta, y solo esa puede leerla. El alta de un usuario no sirve para la tarea.
- **El código** se guarda un momento en la carpeta de datos protegida, el agente lo borra al leerlo y nunca aparece en la orden de la tarea.
- **Se niega** si la carpeta de datos ya existe con otros permisos: en `ProgramData` cualquiera puede crear carpetas.
- **Actualizar** es repetir `-Action Install`: conserva la configuración y deja la tarea desactivada. Se activa a mano en el Programador de tareas; no hace falta otra alta.

### Antes de instalarla

1. **Autorizar los informes reales,** o usar un equipo del laboratorio con esa decisión tomada.
2. **Que todo el equipo confíe en el certificado del servidor.** Hoy solo confía el usuario actual: `LocalService` lo rechazaría. Instalar otro necesita autorización.
3. **Que el equipo llegue al servidor.** KERASS solo atiende en `127.0.0.1`.

### Si algo falla

El resultado está en la última línea de `agent.log`:

| `envio=` | Significado y solución |
|---|---|
| `none` | Sin problemas |
| `waiting` | Esperando tras un fallo anterior. Se reintenta solo |
| `unreachable` | No hay conexión con el servidor. La cola se conserva |
| `untrusted` | La cuenta de la tarea no confía en el certificado del servidor. No se ha enviado nada |
| `credential` | Credencial dañada o de otra cuenta. Repetir el alta con `-Replace` |
| `sin_alta` | Falta el alta |
| `busy` | Otra ejecución del agente en marcha |
| `sin_tiempo` | Se cortó por tardar demasiado. La cola se conserva |

Para detenerlo, desactivar la tarea `\KERASS\Agente`. Los informes pendientes caducan a las 24 horas.

## Cómo funciona

```mermaid
flowchart LR
    CF["Configuracion"] --> RC["Recopiladores"]
    RC --> FP["Filtro de privacidad"]
    FP --> RG["Reglas"]
    RG --> IN["Informe JSON"]
    IN --> AR[("Archivo local")]
```

| Archivo de `agent/` | Función |
|---|---|
| `Invoke-KerassAgent.ps1` | Programa principal del diagnóstico: une los pasos |
| `Register-KerassAgent.ps1` | [Alta](#alta-en-el-servicio-central) en el servicio central |
| `Send-KerassReport.ps1` | [Envío](#envío-de-informes) de los informes que esperan en la cola |
| `src/Kerass.Server.psm1` | Conexión HTTPS y credencial cifrada. Solo lo cargan el alta y el envío |
| `src/Kerass.Queue.psm1` | Cola local, esperas y orden de envío. No usa la red |
| `config/agent.config.json` | Umbrales, servicios y dominios |
| `src/Kerass.Config.psm1` | Valida la configuración |
| `src/Kerass.Collectors.psm1` | Lee el equipo y devuelve hechos |
| `src/Kerass.Runner.psm1` | Limita el tiempo de cada recopilador |
| `src/Kerass.Rules.psm1` | Interpreta los hechos |
| `src/Kerass.Report.psm1` | Filtra los datos, crea el JSON y lo guarda |
| `src/Kerass.Console.psm1` | Muestra el resumen en pantalla |
| `tests/` | Pruebas automáticas |

Si un recopilador falla o se bloquea, los demás continúan y el informe indica qué no se pudo medir. Para automatizar el agente hay que iniciarlo con `powershell.exe -File`: así el proceso se cierra aunque algo siga bloqueado.

## Qué información recopila

| Área | Datos |
|---|---|
| CPU | Núcleos, frecuencia, uso medio y máximo de tres muestras |
| RAM | Total, disponible y porcentaje usado |
| Disco | Tamaño y espacio libre de unidades locales; salud según Windows |
| Servicios | Estado y tipo de inicio de los servicios configurados |
| Red | Tipo de adaptador, si usa DHCP, si la dirección es válida, respuesta de la puerta de enlace y conectividad según Windows |
| DNS | Si resuelve cada nombre configurado y cuánto tarda |
| Sistema | Versión y compilación de Windows |

**No incluye** el nombre del equipo ni del usuario, direcciones IP o MAC, números de serie, rutas, líneas de comandos, eventos de Windows ni credenciales. Los nombres DNS aparecen como `probe-1`, no con el dominio.

El filtro funciona con una lista de campos permitidos: lo que no está previsto se descarta.

### Actividad de red

El informe nunca sale del equipo, pero las pruebas de red del diagnóstico generan tráfico:

- **DNS:** consulta los nombres configurados al servidor DNS del equipo. Por defecto, `example.com` y `microsoft.com`.
- **Ping:** solo a la puerta de enlace de la red local.

Para no hacer consultas DNS, se deja `"dns_probes": []` en la configuración.

## Cómo interpreta los resultados

| Regla | Condición por defecto | Gravedad |
|---|---|---|
| `disk.low_space` | Menos del 10 % libre / menos del 5 % | Aviso / crítico |
| `disk.unhealthy` | Windows indica aviso / fallo | Aviso / crítico |
| `memory.low_available` | Menos del 10 % disponible / menos del 5 % | Aviso / crítico |
| `service.stopped` | Servicio automático que no está en ejecución | Aviso |
| `network.disconnected` | Sin conexión o sin dirección válida | Crítico |
| `network.no_internet` | Windows no detecta Internet y se esperaba tenerlo | Aviso |
| `network.gateway_unreachable` | No responde y tampoco hay Internet | Aviso |
| `dns.internal_failed` | No se resuelve ningún nombre interno | Crítico |
| `dns.external_failed` | Hay nombres internos configurados, no han fallado todos y no se resuelve ningún nombre externo | Aviso |
| `dns.resolution_failed` | No se resuelve ningún nombre y no hay nombres internos configurados | Crítico |
| `dns.name_failed` | Falla solo alguno de los internos o de los externos | Aviso |

Si el equipo está desconectado, solo se señala esa causa; los fallos de DNS e Internet son su consecuencia. Si fallan todos los nombres internos, tampoco se señalan los externos.

El **estado general** es:

- `critical`: hay algún hallazgo crítico.
- `warning`: hay algún aviso, **o algo no se pudo comprobar**.
- `ok`: todo se midió y no hay hallazgos.

En `agent/config/agent.config.json` se pueden cambiar los umbrales de disco y memoria, los servicios vigilados y su gravedad, los dominios de prueba y su tipo, si se espera acceso a Internet, el número de muestras de CPU y el límite de tiempo. Las condiciones de las reglas de red, DNS y salud del disco son fijas. Un valor no válido detiene el agente con un mensaje.

### Redes internas y aisladas

El agente no puede adivinar si una red sin Internet está aislada a propósito o averiada. Por eso se declara en la configuración:

| Campo | Valores | Si falta |
|---|---|---|
| `external_access` | `expected`: se espera Internet; `not_expected`: la red está aislada a propósito | `expected` |
| `scope`, en cada nombre de `dns_probes` | `internal`: nombre de la organización; `external`: nombre de Internet | `external` |

Los archivos de configuración anteriores siguen siendo válidos y dan el mismo resultado.

Ejemplo para una red aislada. Son solo los campos que cambian: hay que partir de una copia completa de `agent.config.json` e indicarla con `-ConfigPath`.

```json
"external_access": "not_expected",
"dns_probes": [
  { "id": "probe-1", "name": "empresa.test", "scope": "internal" },
  { "id": "probe-2", "name": "servidor.empresa.test", "scope": "internal" }
]
```

Con `not_expected`:

- **Los fallos del DNS interno se señalan igual.** También un adaptador desconectado, una puerta de enlace que no responde y los demás problemas.
- Los nombres externos se siguen consultando y aparecen en el informe, pero sus fallos no generan hallazgos ni cambian el estado general. Quitarlos evita esperas.
- No se avisa de la falta de Internet.

## Cómo se genera el JSON

Sigue el [contrato de datos](architecture/OVERVIEW.md#contrato-de-datos). Hay informes ficticios en [`contracts/examples`](../contracts/examples):

- `report-ok.json`: equipo sano.
- `report-problems.json`: varios problemas.
- `report-collection-errors.json`: comprobaciones que no se pudieron hacer.

Los tres indican `windows-11` como sistema, pero sus datos son inventados: **no proceden de una ejecución en Windows 11 ni demuestran que el agente funcione allí**.

Cada comprobación tiene un `status` que indica si se pudo **medir**. Un nombre DNS que no resuelve tiene `status: ok` y `resolved: false`: la medición fue correcta y el resultado, malo.

Hay dos identificadores aleatorios. `report_id` cambia en cada informe; `installation_id` se crea la primera vez y se guarda en `installation.json`. Si ese archivo se daña, el agente se detiene en lugar de inventar otra identidad.

## Pruebas

### Resultados

El agente ha pasado de 79 pruebas automáticas, al cerrar la fase 1, a 125, al cerrar la fase 2, a [167](#pruebas-del-alta-bloque-4d), con el alta, a [228](#pruebas-del-envío-entrega-9), con el envío, y a [263](#pruebas-de-la-ejecución-automática-bloque-10b), con la ejecución automática.

Realizadas el 23 de diciembre de 2026 en el equipo de desarrollo, al cerrar la fase 1:

| Entorno de validación | Valor |
|---|---|
| Sistema operativo | Windows 10 Pro 22H2, compilación 19045 |
| PowerShell (`PSVersion`) | 5.1.19041.6456 |
| Edición (`PSEdition`) | Desktop, es decir, Windows PowerShell, la que incluye Windows |
| Windows 11 | **No probado** |
| PowerShell 7 (edición Core) | No probado entonces. [Después](#compatibilidad-con-powershell-766-bloques-10a-y-10b) se usó la 7.6.6 sin instalarla |

Los resultados siguientes solo valen para ese entorno. Los del laboratorio están [más abajo](#validación-en-el-laboratorio-fase-2).

| Prueba | Resultado |
|---|---|
| Pruebas automáticas (cierre de la fase 1) | 79 de 79 superadas |
| Errores introducidos a propósito en copias temporales del código | 9 de 9 detectados por las pruebas |
| Ejecución real con la configuración original | `CORRECTO`, sin hallazgos |
| Ejecución real con el aviso de disco al 50 % | `AVISO`: detecta la unidad C: con un 23 % libre |

En la última prueba no había un problema real: se subió temporalmente el umbral para comprobar que la regla funciona. Después se restauró la configuración original (`warning: 10`, `critical: 5`).

La prueba de errores introducidos a propósito sirve para evaluar las propias pruebas: si se estropea el código y ninguna falla, no estaban vigilando bien. Se hizo a mano y no forma parte de las 79.

### Pruebas automáticas finales de la fase 2

Realizadas el 24 de diciembre de 2026:

| Entorno | PowerShell | Total | Correctas | Omitidas | Fallidas | Código de salida |
|---|---|---|---|---|---|---|
| Equipo de desarrollo, Windows 10 Pro 22H2 | 5.1.19041.6456 (Desktop) | 125 | **125** | 0 | 0 | 0 |
| Cliente del laboratorio, Windows 10 Enterprise Evaluation 22H2 | 7.6.6 (Core) | 125 | **124** | 1 | 0 | 0 |

**Por qué hay una prueba omitida.** «traduce un acceso denegado real de Windows a not_permitted» hace una consulta sobre el estado del disco que Windows deniega a un usuario sin privilegios. El disco virtual del laboratorio no admite esa consulta y responde `NotSupported`: no hay un acceso que denegar. No es un fallo del agente ni del contrato: el agente no usa esa consulta y traduce la respuesta a `not_supported`. La traducción de `AccessDenied` a `not_permitted` se comprueba en los dos entornos con un error simulado.

Una prueba omitida se cuenta aparte: no es correcta ni fallida.

### Pruebas de la ejecución automática (bloque 10B)

Obtenidas el 25 de diciembre de 2026, solo con informes ficticios. **No se instaló nada, no se crearon tareas y no se cambiaron permisos del equipo.**

| Comprobación | Resultado |
|---|---|
| Pruebas del agente, PowerShell 5.1 | 263 correctas de 263; 35 son nuevas |
| Alta y envío contra una API desechable, PowerShell 5.1 | 30 y 45 correctas; 17 más con un certificado en el que Windows no confía |
| Defectos introducidos en copias | 14 detectados de 14; dos, después de reforzar las pruebas |
| PowerShell 7.6.11 **en Linux** | Sintaxis de todos los scripts, limpieza, registro y tiempo máximo, correctos |
| PowerShell 7.6.6 en Windows | [Mismos resultados que en la 5.1](#compatibilidad-con-powershell-766-bloques-10a-y-10b) |

En la ronda contra la API, el diagnóstico se sustituye por un ejemplo ficticio, para que no salga nada del equipo. La definición de la tarea y los permisos se comprueban en memoria. **Sin probar:** una instalación real, la cuenta `LocalService` y el alta con ella.

### Compatibilidad con PowerShell 7.6.6 (bloques 10A y 10B)

Comprobada el 25 de diciembre de 2026 en el equipo de desarrollo, con Windows 10 Pro 22H2. PowerShell 7.6.6 **no se instaló:** se extrajo de su instalador oficial, con la firma comprobada, en una carpeta temporal que después se borró. Solo se usaron datos ficticios, y contenedores y bases desechables.

| Prueba | PowerShell 5.1 | PowerShell 7.6.6 |
|---|---|---|
| Alta, `Test-KerassEnrollment.ps1` | 30 de 30 | 30 de 30 |
| Envío y ronda ficticia, `Test-KerassDelivery.ps1 -TrustedCertificate` | 45 de 45 | 45 de 45 |
| Envío con un certificado en el que Windows no confía, `Test-KerassDelivery.ps1` | 17 de 17 | 17 de 17 |
| Mantenimiento y copias, `Test-KerassMaintenance.ps1` | 41 de 41 | 41 de 41 |
| Operación, `Test-KerassOperations.ps1` | 56 de 56 | 56 de 56 |

- **Las nueve comprobaciones del alta que quedaron pendientes** en el primer intento con la 7.6.6 pasan en las dos versiones: sustitución y revocación de la credencial, respuesta que no termina, límite de altas y ausencia de secretos e informes.
- **Baterías generales:** la del agente, 263 de 263, se ejecutó en la 7.6.6 antes de corregir los guiones de prueba. Después no se repitieron ni esa ni la del servidor, porque su código no cambió.
- **No hubo defectos en el producto.** Los encontrados estaban en los guiones de prueba: dos ejecutaban siempre la 5.1, dos pasaban mal las comillas a Docker desde la 7 y uno usaba una función que no existe en ella.
- **Contenedores ajenos:** `Test-KerassDelivery.ps1` comprueba que siguen igual al terminar. Acepta, con un aviso, que Docker haya reiniciado por su cuenta uno que terminó; detenerlo, reiniciarlo, sustituirlo o cambiar su red sigue siendo un fallo. El aviso no distingue por qué terminó.
- **Sin probar en ninguna versión:** una instalación real, las tareas de Windows, la cuenta `LocalService` y la activación en el laboratorio.

### Pruebas del alta (bloque 4D)

Realizadas el 25 de diciembre de 2026 en el equipo de desarrollo, con PowerShell 5.1.19041.6456:

| Prueba | Resultado |
|---|---|
| Pruebas automáticas del agente | **167 de 167:** las 125 anteriores, 38 del alta y 4 de seguridad por los dos archivos nuevos |
| Alta contra la API real, con una base desechable | **30 de 30** |
| Defectos introducidos a propósito en copias | 8 detectados de 8 |

- **Códigos:** correcto, usado, cancelado y caducado; instalación de otra ficha y límite de altas.
- **Servidores no fiables:** certificado desconocido o de otra dirección, redirección, y respuestas falsas, enormes, cortadas o que no terminan.
- **Averías:** base de datos parada y respuesta perdida, con recuperación en los dos casos.
- **Credencial:** la API la reconoce; tras sustituirla o revocarla, la rechaza.
- **Privacidad:** ningún secreto en los mensajes, en los registros ni en claro en el disco. Ningún informe, incidencia ni ticket guardado.

Las pruebas encontraron un defecto, ya corregido: al sustituir una credencial podía fallar la protección del archivo sin que el alta se detuviera.

**Alta en el entorno real de KERASS.** El mismo día se dio de alta «Puesto ficticio 2», sin conexión con LEVIAIR. El responsable del proyecto emitió el código y lo pegó en su terminal; la identidad de su equipo no se usó.

| Comprobación | Resultado |
|---|---|
| Credencial registrada en la ficha correcta | Sí |
| Archivo cifrado, con permiso solo para la cuenta actual | Sí |
| Con la credencial activa | La API la reconoce: 422 a un cuerpo vacío, que no es un informe y no se guarda |
| **Tras revocarla** | **La API la rechaza: 401** |
| Informes, incidencias y tickets | Sin cambios: 3, 1 y 1, los que ya había |

#### Validación del alta en PowerShell 7

Hecha el 25 de diciembre de 2026 en el cliente del laboratorio, con Windows 10 Enterprise Evaluation y PowerShell 7.6.6. Los resultados los comunicó el responsable del proyecto, que ejecutó las pruebas a mano.

| Prueba | Resultado |
|---|---|
| Alta sin red, contra una API imitada | **38 de 38,** ninguna omitida |
| Pruebas automáticas del alta (`Server.Tests.ps1`) | **38 de 38,** ninguna omitida |
| Alta manual, introduciendo un código | Correcta |
| Credencial cifrada con DPAPI para la cuenta actual | Sí |
| Certificado temporal de la prueba | Retirado |
| Informes enviados | Ninguno |

Que las dos primeras sumen 38 es una coincidencia: son pruebas distintas.

**Qué no demuestra.** La API imitada funciona dentro de la propia prueba y reproduce las respuestas de KERASS: se validó el agente, no su conexión con el servicio real desde PowerShell 7. Las pruebas completas del agente se ejecutaron allí [después](#validación-del-envío-en-powershell-7), con la entrega 9.

**Defecto corregido antes de esta validación.** En PowerShell 7, con el servidor apagado, el agente decía que no se sabía si el código se había gastado. Ahora indica que no llegó a enviarse, como en la 5.1.

**Sin validar en ninguna versión:** el alta con una cuenta de servicio.

### Pruebas del envío (entrega 9)

Realizadas el 25 de diciembre de 2026 en el equipo de desarrollo, con PowerShell 5.1.19041.6456 e informes ficticios:

| Prueba | Resultado |
|---|---|
| Pruebas automáticas del agente | **228 de 228:** las 167 anteriores y 61 de la cola y el envío |
| Extremo a extremo contra la API real, con el certificado de desarrollo en solo lectura y una base desechable | **41 de 41** |
| Certificado falso, con todo el entorno desechable | **17 de 17** |
| Alta contra la API real, repetida porque ahora comparte la conexión HTTPS con el envío | **30 de 30** |
| Defectos introducidos a propósito en copias | 16 detectados de 16 |

Las 41 y las 17 incluyen las comprobaciones de aislamiento y limpieza del propio entorno.

- **Entrega:** el informe se guarda idéntico, y repetirlo no lo duplica.
- **Averías:** con la base parada, el servidor apagado o la respuesta perdida, nada se pierde y cada informe acaba guardado una sola vez.
- **Revocación:** el informe espera en la cola y llega tras repetir el alta.
- **Servidores no fiables:** certificado falso o de otra dirección, redirección y respuestas hostiles. Ninguno hizo perder un informe.
- **Incidencias:** las abre el informe actual, no uno atrasado.
- **Privacidad:** ningún secreto en mensajes, registros ni en claro en el disco.

**LEVIAIR no se utilizó** y no se generó ningún ticket. Tampoco se usó la base real de KERASS, que se probó [aparte, el mismo día](#validación-contra-el-kerass-real).

#### Validación del envío en PowerShell 7

Hecha el 25 de diciembre de 2026 en el cliente del laboratorio, con Windows 10 Enterprise Evaluation y PowerShell 7.6.6, a partir del commit `4baac1b`. Los resultados los comunicó el responsable del proyecto, que ejecutó las pruebas a mano.

| Prueba | Total | Correctas | Omitidas | Fallidas |
|---|---|---|---|---|
| Pruebas automáticas completas del agente | 228 | **226** | 2 | 0 |
| Alta y envío sin red, contra una API imitada | 65 | **65** | 0 | 0 |

- **Permisos:** la batería completa se ejecutó con una cuenta local estándar, sin permisos de administrador.
- **Las dos omisiones están justificadas:**
  - «traduce un acceso denegado real de Windows a not_permitted» (`Collectors.Tests.ps1`): Windows respondió `NotSupported` a la consulta sobre el estado del disco, así que no hubo un acceso denegado que comprobar. Es [el mismo caso que en la fase 2](#pruebas-automáticas-finales-de-la-fase-2). El motivo se deduce del código: la prueba solo se omite por esa respuesta o por ejecutarse como administrador, y la cuenta no lo era.
  - «cubre todos los errores que el servidor da a un informe» (`Send.Tests.ps1`): la ISO no incluye el código del servidor.
- **Qué se comprobó:** errores de conexión, 429, 503, respuesta perdida, duplicados, revocación, certificados incorrectos y redirecciones.
- **Certificados:** la validación estuvo siempre activa, con una autoridad de certificación temporal que se retiró al terminar.
- **Privacidad:** ningún secreto en los mensajes del agente ni en las carpetas examinadas.
- **No se envió ningún informe real** ni se generaron tickets en LEVIAIR.

**Qué no demuestra.** La API imitada funciona dentro de la propia prueba. Se ha validado el agente, no su conexión con el servicio KERASS.

#### Validación contra el KERASS real

Hecha el 25 de diciembre de 2026 en el equipo de desarrollo, con Windows PowerShell 5.1, la API y la base permanente de KERASS. Se usó solo el equipo «Puesto ficticio 2», de la organización `Pruebas`, y un informe sintético basado en `report-ok.json`.

| Comprobación | Resultado |
|---|---|
| Alta con `Register-KerassAgent.ps1 -Replace` | Correcta |
| Primer envío | Aceptado y guardado una sola vez, para el equipo correcto |
| Huella SHA-256 | `dab25e11b337faf53094a04c2fa6d7bf0ee7891351b6a440498476f7ebd48112`, igual en el archivo y en la base |
| Reinicio de la base y de la API | La fila sigue idéntica |
| Reenvío de los mismos bytes | Reconocido como duplicado, sin crear otra fila |
| Registros de la API y de la base | Sin secretos ni datos personales |
| Credencial | Revocada al terminar. No quedan credenciales activas ni códigos abiertos |

| Recuento en la base | Antes | Después |
|---|---|---|
| Informes | 3 | 4 |
| Estados de equipos | 1 | 2 |
| Credenciales, contando las revocadas | 3 | 4 |
| Códigos de alta | 5 | 6 |
| Entradas de auditoría | 18 | 21 |
| Organizaciones / equipos | 1 / 2 | 1 / 2 |
| Incidencias / tickets / autorizaciones de envío | 1 / 1 / 1 | 1 / 1 / 1 |
| Migraciones | 5 | 5 |

- **LEVIAIR no se conectó ni se modificó.** Sus seis contenedores siguieron en marcha. No se crearon tickets en KERASS ni se modificó el existente.
- **Copia de seguridad previa:** creada, con su SHA-256 comprobado, leída entera y con sus filas comparadas con la base. **No se restauró en otra base.**
- **Al terminar,** la API y la base quedaron detenidas.

**Incidencia de privacidad.** El envío se lanzó con `-Verbose`, y PowerShell mostró las rutas de los módulos que cargaba, del tipo `C:\Users\<usuario>\...`, con el nombre del usuario de Windows. Solo salieron en la consola local: no se enviaron al servidor ni aparecen en sus registros. No es un defecto funcional del agente, pero sí una [limitación](#limitaciones) de la salida detallada.

#### Qué falta por probar del envío

| Recorrido | PowerShell 5.1 | PowerShell 7.6.6 |
|---|---|---|
| Contra una API imitada | No hace falta: se probó con la real | **Validado** |
| Contra la API real, con una base desechable | **Validado** | [**Validado**](#compatibilidad-con-powershell-766-bloques-10a-y-10b) |
| Contra el servicio KERASS real, con su base permanente | [**Validado**](#validación-contra-el-kerass-real) | Pendiente |

Lo pendiente necesita autorización expresa. Tampoco se ha probado con una cuenta de servicio ni desde un equipo distinto del que aloja el servidor.

### Validación en el laboratorio (fase 2)

Resultados comunicados por el responsable del proyecto, que hizo las pruebas a mano, y documentados el 24 de diciembre de 2026. Los informes reales no se guardan en el repositorio, que es público; por el mismo motivo se omiten los nombres y las direcciones del laboratorio.

#### Entorno

| Elemento | Valor |
|---|---|
| Virtualización | Hyper-V |
| Servidor: controlador de dominio y DNS | Windows Server 2025 Standard Evaluation Core |
| Cliente, unido al dominio de pruebas | Windows 10 Enterprise Evaluation 22H2 |
| Dominio de pruebas | Active Directory, con un nombre interno que no existe en Internet |
| Red | Red privada aislada, sin puerta de enlace ni Internet; el cliente usa el servidor como DNS |
| PowerShell en el cliente | Windows PowerShell 5.1 y PowerShell 7.6.6 |

#### Procedimiento

1. Copiar las carpetas `agent` y `contracts` completas al cliente. La segunda solo hace falta para las pruebas automáticas.
2. Crear una configuración propia para la [red aislada](#redes-internas-y-aisladas): `external_access` con el valor `not_expected`, como nombres internos el dominio de pruebas y el nombre completo del servidor, y el nombre externo `example.com`.
3. Ejecutar el agente con esa configuración, mediante `-ConfigPath`, en las dos versiones de PowerShell.
4. Detener el servicio DNS en el servidor con `Stop-Service DNS`. En el cliente, con PowerShell 7.6.6, vaciar la caché con `Clear-DnsClientCache`, comprobar con `Resolve-DnsName` que el dominio de pruebas ya no resuelve y ejecutar el agente.
5. Iniciar de nuevo el servicio en el servidor con `Start-Service DNS`. En el cliente, también con PowerShell 7.6.6, comprobar que el dominio de pruebas vuelve a resolver y ejecutar el agente otra vez.

Vaciar la caché es importante: sin ello, Windows podría responder de memoria y ocultar la caída.

#### Resultados

| Prueba | Resultado |
|---|---|
| Ejecución en Windows PowerShell 5.1 | Correcta: `CORRECTO`, sin hallazgos |
| Ejecución del agente actualizado en PowerShell 7.6.6 | Correcta |
| Tres ejecuciones independientes en PowerShell 7.6.6 | Código de salida `0` en las tres |
| CPU, RAM, disco, servicios y adaptador de red | Detectados correctamente |
| DNS interno: el dominio de pruebas y el nombre completo del servidor | Resuelven |
| Sin Internet y sin resolver `example.com` | No genera hallazgos, como se había configurado |
| Fallo real del DNS interno, en PowerShell 7.6.6 | Detectado: `CRÍTICO` |
| Recuperación del DNS interno, en PowerShell 7.6.6 | Detectada: `CORRECTO`, sin hallazgos |

#### Detección y recuperación del fallo DNS

En el cliente, toda la prueba se hizo con **PowerShell 7.6.6**. No se verificó la versión de PowerShell de la consola del servidor, que solo se usó para detener e iniciar el servicio.

| Momento | Servicio DNS del servidor | Dominio de pruebas en el cliente | Estado del agente | Hallazgo |
|---|---|---|---|---|
| Fallo | Detenido | No resuelve | `CRÍTICO` | «No se resuelve ningún nombre interno: posible fallo del DNS de la red (internal)» |
| Recuperación | Iniciado de nuevo | Resuelve a la dirección del servidor | `CORRECTO` | Ninguno |

El mensaje corresponde a la regla `dns.internal_failed`. El agente solo detectó el problema: el servicio se detuvo y se inició a mano.

#### Errores encontrados y corregidos

- **Falso `CRÍTICO` en una red aislada.** El agente solo consultaba nombres de Internet y daba un crítico aunque el DNS interno funcionara. Se corrigió con la decisión [D-31](architecture/DECISIONS.md#d-31-dns-interno-dns-externo-y-redes-aisladas).
- **Formato distinto de algunos porcentajes.** Un valor como `99,96` se redondeaba a `100`, pero se guardaba como decimal: la 5.1 lo escribe como `100` y la biblioteca JSON de PowerShell 7, como `100.0`. El valor era correcto; ahora se guarda como entero. Se encontró al investigar un fallo de las pruebas en PowerShell 7.6.6. Es su causa más probable, pero no se pudo confirmar porque no se conservó el mensaje de error.

La prueba real del fallo DNS y las tres ejecuciones independientes son anteriores a la segunda corrección, que solo afecta al formato de esos números. Las pruebas automáticas finales son posteriores a ambas.

### Qué está validado, simulado y pendiente

| Situación | Validado en el laboratorio | Solo simulado en las pruebas | Pendiente |
|---|---|---|---|
| Ejecución normal, en PowerShell 5.1 y 7.6.6 | Sí | – | – |
| Resolución de nombres internos | Sí | – | – |
| Red aislada: fallo del DNS externo sin hallazgos | Sí | – | – |
| Fallo total del DNS interno y recuperación | Sí, en 7.6.6 | – | Repetirlo en 5.1 |
| Fallo de solo parte de los nombres internos | No | Sí | Prueba real |
| Cliente con un servidor DNS equivocado | No | No | Prueba real |
| Disco lleno, poca memoria, servicio detenido o adaptador desconectado | No | Sí | Prueba real |
| Recopilador bloqueado | No | Sí, en 5.1 y 7.6.6 | – |
| Acceso denegado por Windows | No; el disco virtual no lo permite | Sí, y con una consulta real en el equipo de desarrollo | – |
| Windows 11 | No | No | [Aplazado](architecture/DECISIONS.md#d-32-validación-en-windows-11-aplazada) por requisitos de hardware |

«Simulado» significa que las pruebas automáticas usan datos o errores preparados: comprueban la lógica del agente, no una avería real.

Tampoco se han comparado directamente los informes de las dos versiones de PowerShell. Sí se ha comprobado que los de ambas cumplen el mismo contrato.

### Cómo repetirlas

En una consola **sin permisos de administrador**, con la versión de PowerShell que se quiera probar:

```powershell
.\agent\tests\Invoke-KerassTests.ps1
```

La primera línea del resultado indica la versión utilizada. El código de salida es `0` si ninguna prueba falla, aunque haya omitidas.

Usan Pester 3.4, incluido en Windows 10; no hay que instalar nada. Simulan averías sin tocar el equipo y ejecutan también el agente real en una carpeta temporal. Una de ellas usa una copia temporal del agente con un recopilador bloqueado. No necesitan el servidor.

El alta se prueba además contra una API con una base vacía en memoria. Tarda alrededor de un minuto y retira sus contenedores al terminar:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\deploy\agent-test\Test-KerassEnrollment.ps1
```

Necesita Docker, las imágenes de KERASS ya compiladas y el certificado en el que Windows confía, que usa en solo lectura. No descarga nada, ni toca la base real, la identidad del equipo o LEVIAIR. `-Keep` conserva los contenedores para examinarlos.

El envío tiene su propia prueba, con las mismas necesidades. Usa los ejemplos ficticios de `contracts/examples` y comprueba el aislamiento antes de arrancar nada:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\deploy\agent-test\Test-KerassDelivery.ps1 -TrustedCertificate
```

Sin `-TrustedCertificate` crea un certificado desechable en el que Windows no confía, y comprueba que el agente se niega a enviar. Con `-CheckOnly` solo revisa el aislamiento.

Estas dos pruebas, y las de operación y mantenimiento, usan la versión de PowerShell con la que se lanzan: para la 7, basta cambiar `powershell.exe` por `pwsh`.

**En el laboratorio, con PowerShell 7,** el alta y el envío se prueban sin red, Docker ni servidor:

1. En el equipo de desarrollo, crear una ISO con los archivos de un commit. Se guarda en `%LOCALAPPDATA%\KERASS9-iso`, que no debe existir antes. Con `-CheckOnly` solo muestra el contenido previsto:

   ```powershell
   .\deploy\agent-test\New-KerassTransferIso.ps1 -Commit <commit> -CheckOnly
   .\deploy\agent-test\New-KerassTransferIso.ps1 -Commit <commit>
   ```

   Lleva el agente completo con sus pruebas, los tres ejemplos ficticios, la prueba sin red y `SHA256SUMS.txt`. La lista sale del commit. Si encuentra un archivo inesperado o algo con forma de secreto, se detiene.

2. Conectar la ISO a la máquina virtual, a mano, y copiar su contenido a una carpeta.
3. Desde esa carpeta, con PowerShell 7 y **sin permisos de administrador**:

   ```powershell
   pwsh -NoProfile -ExecutionPolicy Bypass -File .\agent\tests\Invoke-KerassTests.ps1
   pwsh -NoProfile -ExecutionPolicy Bypass -File .\Test-KerassEnrollmentOffline.ps1 -Paste
   ```

   La primera orden ejecuta el diagnóstico real de esa máquina en una carpeta temporal, sin enviarlo. La segunda usa solo informes ficticios. Es normal que se omita la prueba que compara con el código del servidor, porque no viaja en la ISO.

Windows pide confirmación al añadir un certificado temporal y al retirarlo: hay que aceptar las dos veces. `-Paste` añade la prueba manual, con un código inventado.

Los resultados obtenidos están en [Validación del envío en PowerShell 7](#validación-del-envío-en-powershell-7).

## Limitaciones

- **Solo se ha probado en Windows 10 22H2**, en dos entornos: el equipo de desarrollo y un cliente virtual, los dos con PowerShell 5.1 y 7.6.6. Falta Windows 11, que es la plataforma principal: su validación está aplazada. Varias averías solo se han probado [con datos simulados](#qué-está-validado-simulado-y-pendiente).
- **Es una foto de un instante.** No guarda historial ni distingue un pico de memoria de un problema continuado, por lo que puede dar algún aviso temporal. Es un comportamiento aceptado. El uso de CPU se mide, pero no genera avisos.
- **La conectividad es la opinión de Windows**, que puede equivocarse con algunos proxies o cortafuegos. No se prueba ningún sitio web.
- **DNS:** Windows puede responder desde su memoria temporal (caché) y ocultar un fallo reciente, también del DNS interno. Solo se consultan direcciones IPv4. Que un dominio resuelva no demuestra que Active Directory funcione.
- **Red aislada:** si se declara `not_expected` en un equipo que sí necesita Internet, ese fallo no se señalará. El informe no indica qué se había declarado.
- **Red:** se analiza una sola conexión, la principal. Una VPN puede cambiar el resultado.
- **A mano, los informes se acumulan:** solo la [ronda automática](#una-ronda) borra los antiguos de `reports` y `rejected`.
- **Se ejecuta a mano:** la [tarea programada](#ejecución-automática) está preparada, pero no instalada, y no se ha probado con `LocalService`.
- **Los informes reales no están autorizados.** El [envío](#envío-de-informes) solo se ha probado con informes ficticios.
- **El envío contra el servicio KERASS real solo se ha probado en PowerShell 5.1,** con un informe ficticio. En la 7 requiere [autorización](#qué-falta-por-probar-del-envío).
- **`-Verbose` puede mostrar el nombre del usuario de Windows,** dentro de las rutas de los módulos que carga PowerShell. Solo aparece en la consola local, pero conviene no usarlo si la salida se va a guardar o compartir, o revisarla antes.
- **La credencial depende de la cuenta de Windows:** si el agente pasa a ejecutarse con otra, hay que repetir el alta.
- **El alta y el envío usan solo TLS 1.2 y no admiten proxy.** Basta para el uso actual, dentro del mismo equipo.
- **No crea tickets en LEVIAIR** ni en otra plataforma.
- **No ejecuta reparaciones:** solo informa.
- El [JSON Schema](CONTRATO.md) define el formato exacto, pero el agente no lo usa: comprueba el contrato con sus propias pruebas.

## Diferencias con el diseño

Los [documentos de arquitectura](architecture/OVERVIEW.md) se escribieron antes que el agente. Las cuatro diferencias están [resueltas](architecture/DECISIONS.md#diferencias-entre-el-diseño-y-la-implementación):

| Tema | Diseño original | Implementación | Decisión |
|---|---|---|---|
| Memoria baja | Sin avisos hasta tener servidor e historial | Avisa con una sola medición | Se mantiene |
| Salida a Internet | Prueba HTTPS propia | Conectividad que indica Windows | Se mantiene |
| Estado general | No figuraba en el contrato | Campo `overall_status` | Forma parte del formato |
| Validación del contrato | JSON Schema común | Pruebas del agente | [Esquema](CONTRATO.md) creado en la fase 3; el agente no lo usa |
