# Servicio central

Servicio central de KERASS, en desarrollo: las entregas [1](architecture/PHASE-3.md#entrega-1-esqueleto-que-arranca), [2](architecture/PHASE-3.md#entrega-2-contrato-y-validación) y [3](architecture/PHASE-3.md#entrega-3-base-de-datos-y-aislamiento) de la fase 3A. [Da de alta equipos](#alta-de-un-equipo) y [recibe y guarda sus informes](#recepción-de-informes) en una [base de datos](#base-de-datos) que separa organizaciones y equipos. El agente puede [darse de alta](AGENTE-POWERSHELL.md#alta-en-el-servicio-central) y [enviarle informes](AGENTE-POWERSHELL.md#envío-de-informes) a mano. **Solo se ha probado con datos ficticios:** los informes reales siguen sin autorizarse.

De la [entrega 4](architecture/PHASE-3.md#entrega-4-identidad-de-los-equipos), identidad de los equipos, están cerrados los bloques 4A ([solo HTTPS](#https)) y 4B ([identidad](#identidad-de-los-equipos) y [herramienta](#herramienta-de-administración)). También el 4C, alta y recepción guardada, aprobado y aplicado al entorno del usuario en la entrega 2 de 3B.3. La [entrega 5](architecture/PHASE-3.md#entrega-5-recepción-sin-duplicados) está completada: su última pieza, la [consulta del estado y de los informes](#consultar-el-estado-y-los-informes), se ha probado en una base desechable y [en la real](#en-la-base-real), con datos ficticios. El 4D, el [alta desde el agente](AGENTE-POWERSHELL.md#alta-en-el-servicio-central), está validado en PowerShell 5.1 y 7.6.6 y cerrado; no cambió el servicio. La [entrega 6](architecture/PHASE-3.md#entrega-6-fallos-y-límites), fallos y límites, está completada con [pruebas de caída de la base](#fallos-y-límites-entrega-6) y la descripción OpenAPI. La [entrega 7](architecture/PHASE-3.md#entrega-7-https), que comprueba los [controles de seguridad](#controles-de-seguridad-entrega-7) exigidos antes de recibir informes reales, está completada y corrigió un defecto de la API. No cambió el servicio la [entrega 9](architecture/PHASE-3.md#entrega-9-envío-desde-el-agente), el envío desde el agente, validada contra esta API en PowerShell 5.1 y 7.6.6.

Del bloque 3B, la integración con LEVIAIR, está implementado el 3B.1: [incidencias](#incidencias) y [tickets](#tickets). Se ha probado con bases desechables y un **LEVIAIR simulado**, y está aprobado. La [conexión con el LEVIAIR real](INTEGRACION-LEVIAIR.md) se probó en 3B.3 con un único ticket ficticio y está **desconectada y en pausa**.

Las reglas están en `Kerass.Core`, una biblioteca que [valida informes](#kerasscore-el-validador) según el [contrato](CONTRATO.md).

Es un entorno de desarrollo local, no una instalación de producción.

## Qué hace falta

Docker Desktop. No hay que instalar .NET en Windows: se compila dentro de un contenedor.

> Si hay otros proyectos configurados para arrancar con Docker, como LEVIAIR, se encenderán al abrirlo. KERASS solo vuelve si estaba en marcha y no se detuvo a mano ([detalle](#arranque-parada-y-reinicio)).

## Cómo ejecutarlo

Desde la carpeta del repositorio, en PowerShell:

```powershell
# Solo la primera vez: crear las contraseñas de la base de datos
powershell -ExecutionPolicy Bypass -File .\deploy\New-KerassEnv.ps1

# Ejecutar las pruebas y retirar después su base de datos
docker compose -f deploy/compose.yaml run --rm --build tests
docker compose -f deploy/compose.yaml --profile test rm -sf tests-db tests-migrate

# Arrancar la base de datos, aplicar las migraciones pendientes y arrancar el servicio.
# ATENCIÓN: en el entorno real aplicaría cualquier migración nueva y exige autorización. Antes, una copia (más abajo, en "Copias de seguridad")
docker compose -f deploy/compose.yaml up -d --build

# Comprobar la configuración de los contenedores, sin arrancar nada (más abajo, en "Comprobar la configuración")
powershell -ExecutionPolicy Bypass -File .\deploy\Test-KerassDeployment.ps1

# Solo la primera vez: ver el certificado y confiar en él (más abajo, en "Confianza en Windows")
powershell -ExecutionPolicy Bypass -File .\deploy\Set-KerassCertificate.ps1

# Comprobar que está en marcha y que puede trabajar
curl.exe -i https://localhost:5443/health/live
curl.exe -i https://localhost:5443/health/ready

# Ver sus registros
docker compose -f deploy/compose.yaml logs api

# Detenerlo y retirar sus contenedores y sus redes. Los datos se conservan
docker compose -f deploy/compose.yaml --profile test down
```

| Parte del comando | Significado |
|---|---|
| `-f deploy/compose.yaml` | Archivo que describe los contenedores |
| `run --rm` | Ejecuta una tarea y borra su contenedor al terminar |
| `up -d` | Arranca el servicio en segundo plano |
| `--build` | Vuelve a crear la imagen si el código ha cambiado |
| `--profile test` | Incluye también los contenedores de pruebas |

> **Con `down -v` se borraría también la base de datos.** Las [copias](#copias-de-seguridad) solo existen si alguien las hace.

La primera vez se descargan las imágenes y los paquetes. Las pruebas terminan con el código `0` si todo va bien y con otro distinto si algo falla.

## Qué responde

La descripción completa, para personas y programas, está en [`contracts/openapi.json`](CONTRATO.md#descripción-de-la-api).

| Petición | Respuesta | Por qué |
|---|---|---|
| `GET /health/live` | 200, `Healthy` | El programa está en marcha |
| `GET /health/ready` | 200, `Healthy`, o 503, `Unhealthy` | Puede trabajar: la base de datos responde y tiene las tablas |
| Una ruta que no existe | 404 | No se da por buena cualquier dirección |
| `POST /health/live` | 405 | La ruta solo admite consultas `GET` |
| Una cabecera `Host` distinta de `localhost` o `127.0.0.1` | 400 | Lista `AllowedHosts` |

**Por qué hay dos rutas de salud.** Si la base de datos se para, reiniciar la API no arregla nada: `live` sigue dando 200 y `ready` da 503. `ready` contesta en unos 2 segundos como máximo y se recupera sola. Tras reiniciar la base, la primera consulta puede dar todavía 503: la API descarta entonces la conexión antigua y abre otra.

### Alta de un equipo

> Bloque 4C, implementado y probado con equipos ficticios ([D-45](architecture/DECISIONS.md#d-45-alta-recepción-guardada-e-integración-con-leviair)). El agente usa la ruta de alta desde el [bloque 4D](AGENTE-POWERSHELL.md#alta-en-el-servicio-central), y la de informes, desde la [entrega 9](AGENTE-POWERSHELL.md#envío-de-informes).

`POST /api/v1/agent/enroll` cambia un [código de alta](#herramienta-de-administración) por la credencial del equipo. El código va en la cabecera y el cuerpo solo lleva la instalación:

```text
Authorization: Bearer kerass_enroll_...
Content-Type: application/json

{"installation_id":"22222222-2222-4222-8222-222222222222"}
```

La respuesta es 201 con `{"credential":"kerass_agent_..."}`. **Es la única vez que se muestra:** si se pierde, hay que emitir otro código para la misma ficha.

| Situación | Código HTTP | `code` | ¿Se gasta el código? |
|---|---|---|---|
| Código ausente, desconocido, usado, cancelado o caducado | 401, sin decir cuál | `unauthorized` | No |
| La instalación ya pertenece a otra ficha de la organización | 409 | `installation_in_use` | No |
| Más de 1 KiB | 413 | `enrollment_too_large` | No |
| Otro campo, o un `installation_id` con otra forma | 422 | `enrollment_invalid` | No |
| Más de 10 peticiones de alta en un minuto, entre todos | 429 | `too_many_requests` | No |

Los demás errores son los mismos que al enviar un informe.

### Recepción de informes

> Empezó como ruta provisional sin autenticación (bloques 2C y 2D). El bloque 4C la ha sustituido: `/api/v1/agent/reports/validate` ya no existe.

`POST /api/v1/agent/reports`, con `Authorization: Bearer <credencial>`, valida un informe y lo guarda.

| Situación | Código HTTP | `code` |
|---|---|---|
| Informe guardado | 202 | No lleva: responde `{"status":"accepted"}` |
| Ya estaba guardado, con los mismos bytes | 202 | No lleva: responde `{"status":"duplicate"}` |
| JSON incorrecto | 400 | `json_invalid` |
| Cuerpo incompleto o mal formado | 400 | `body_incomplete` |
| Credencial ausente, desconocida o revocada | 401 | `unauthorized` |
| El informe es de otra instalación | 403 | `installation_mismatch` |
| Tarda más de 30 segundos en llegar | 408 | `body_timeout` |
| Mismo `report_id` con otro contenido; se conserva el primero | 409 | `report_conflict` |
| Más de 256 KiB | 413 | `report_too_large` |
| No es `application/json` en UTF-8, o viene comprimido | 415 | `unsupported_media_type` |
| Otra versión del contrato | 422 | `version_not_supported` |
| Demasiados elementos | 422 | `too_many_items` |
| No cumple el contrato, o contiene una fecha o un número imposibles | 422 | `report_invalid` |
| Supera un [cupo](#límites) | 429, con `Retry-After` | `too_many_requests` |
| Error inesperado | 500 | `internal_error` |
| La base de datos no responde | 503, con `Retry-After` | `database_unavailable` |
| La validación agota su plazo | 503, con `Retry-After` | `validation_timeout` |
| Ya se validan cuatro informes y no queda hueco en 2 segundos | 503, con `Retry-After` | `service_busy` |

`Retry-After` indica cuántos segundos hay que esperar. Los errores usan *Problem Details*, un formato estándar; `errors` indica qué falla y dónde, sin repetir nada de lo recibido:

```json
{"title":"El informe no cumple el contrato.","status":422,"code":"report_invalid","errors":[{"code":"unknown_field","path":""}]}
```

**Recorrido de una petición:** cupo común → tipo de contenido → credencial → cupo del equipo → lectura con límite de tamaño y de tiempo → turno para validar → `Kerass.Core` → credencial otra vez y guardado → respuesta.

- **Sin credencial válida no se lee el informe.**
- **La credencial se comprueba dos veces,** la segunda en la misma transacción que guarda. Si se revoca mientras llega un informe, ese informe tampoco se guarda. No hay caché.
- **El 202 se envía después de confirmar la transacción.** Si la respuesta se pierde, reenviar los mismos bytes no duplica.
- **El equipo sale de la credencial, nunca del informe.** El `installation_id` del informe solo se compara con el del alta.

#### Si falla la base de datos

| Fallo | Qué ocurre |
|---|---|
| PostgreSQL parado, o su nombre no existe en la red | 503 en unos 3 segundos o menos |
| Congelado | 503 en unos 7 segundos |
| La ficha del equipo está bloqueada por otra operación | 503 a los 5 segundos |
| Se corta justo después de guardar | 503, aunque el informe esté guardado. Al reenviarlo responde `duplicate` |

- **Dos plazos de 5 segundos.** Tanto la API como PostgreSQL cortan una orden que tarda demasiado, y puede adelantarse cualquiera. Hasta la entrega 7, si se adelantaba PostgreSQL, la respuesta era 500 ([D-53](architecture/DECISIONS.md#d-53-controles-de-seguridad-antes-de-recibir-informes)).
- **Siempre 503 con `Retry-After`, nunca 401:** no poder comprobar una credencial no significa que sea falsa.
- **Se recupera sola.** Al volver la base no hay que reiniciar la API. La primera petición puede recibir todavía un 503.
- **En el alta,** si el corte llega justo después de guardar, el código ya se ha gastado y la credencial se pierde: hay que emitir otro código.

#### Límites

| Límite | Valor |
|---|---|
| Informes por minuto, entre todos | 600 |
| Informes por minuto, de un equipo | 60 |
| Envíos a la vez, de un equipo | 4 |
| Altas por minuto, entre todos | 10 |
| Validaciones a la vez | 4 |
| Conexiones a la vez | 100 |

Un equipo averiado agota su cupo, no el de los demás. Los dos cupos comunes se cuentan antes de identificar a nadie, porque Docker oculta la dirección de origen: un programa de este equipo sí podría agotarlos.

#### Detalles

- **Dos barreras de tamaño.** Kestrel, el servidor web de .NET, corta lo que pasa de 256 KiB. Además, nuestra lectura nunca guarda más de un byte por encima. Kestrel cuenta también las marcas de los envíos por trozos (sin `Content-Length`), así que un informe enviado así puede rechazarse algo antes del límite.
- **Dos plazos distintos.** Los 30 segundos son para recibir el cuerpo entero, y dan 408. Los dos segundos de `Kerass.Core` son para comprobarlo, y dan 503.
- **Si el cliente se va,** se deja de leer, no se valida y no se intenta responder 408.
- **Cupo con ventana deslizante.** Cuenta las peticiones del último minuto, que avanza segundo a segundo. .NET lo mueve con un temporizador, así que puede tardar algo más de un minuto en renovarse.
- **Conexiones.** 100 a la vez como máximo; las siguientes se cierran sin respuesta. Quien no termina de enviar las cabeceras en 10 segundos queda fuera.
- **Peticiones que no son HTTP correcto.** Kestrel las rechaza antes de llegar a nuestro código, sin *Problem Details* ni línea de registro.
- **Registros.** Una línea por petición con resultado, bytes leídos y duración. De un error 500 se añaden el tipo de excepción y el método donde ocurrió, nunca el mensaje, que podría citar el informe.
- **Arranque.** El esquema se carga una vez, al empezar. Si no se puede cargar, el servicio no arranca.

## Incidencias

> Bloque 3B.1, implementado y probado con datos ficticios ([D-46](architecture/DECISIONS.md#d-46-incidencias-y-envío-de-tickets)). Aplicado al entorno del usuario en la entrega 2 de 3B.3.

Un informe es una foto de un momento. Una **incidencia** es el problema que continúa entre una foto y otra: cien informes con el disco C: lleno son una sola incidencia. La identifican el equipo, la regla y el objeto, por ejemplo `disk.low_space` en `C:`.

Al guardar un informe nuevo, en la misma transacción:

| El informe | Qué pasa con la incidencia |
|---|---|
| Señala un problema nuevo | Se abre |
| Lo señala otra vez | Sigue abierta. La cuenta de informes correctos vuelve a cero |
| Demuestra que está bien | Se cuenta un informe correcto. Con **dos seguidos**, se cierra |
| No lo pudo medir, o no lo aclara | Sigue abierta. La cuenta vuelve a cero |
| Es más antiguo que el último aplicado | El informe se guarda y no cambia ninguna incidencia |

- **Que el problema no aparezca no basta.** El agente tampoco lo señala si no pudo medirlo o si otra avería lo explica. Con el equipo sin red, por ejemplo, deja de avisar del DNS, y eso no significa que funcione. `IncidentRules.cs` indica qué prueba exige cada regla.
- **Si un problema cerrado reaparece,** es otra incidencia.
- **Relojes equivocados.** Se usa la hora del informe, salvo que esté más de 5 minutos en el futuro o más de 25 horas en el pasado. Entonces cuenta la hora de recepción.
- **Todo o nada.** Si falla cualquier paso, no se guarda ni el informe, y el agente puede reenviarlo.
- **En fila.** Dos informes simultáneos de un equipo se aplican uno detrás de otro.

## Tickets

> Bloque 3B.1, probado con un simulador y, en 3B.2, con una [copia aislada de LEVIAIR](PRUEBA-LEVIAIR.md). **`compose.yaml` no incluye esta configuración**, así que el entorno del usuario no puede enviar nada. La [conexión con el LEVIAIR real](INTEGRACION-LEVIAIR.md) es el bloque 3B.3: se probó con un único ticket ficticio y está desconectada y en pausa.
>
> LEVIAIR crea estos tickets con prioridad **P3 (media)**, aunque el problema sea crítico: la cuenta de KERASS no puede elegirla. Se acepta de forma provisional.

Una incidencia **crítica** crea un **encargo**: una fila que dice «falta crear este ticket». Se guarda junto con la incidencia, así que no se pierde si KERASS se apaga. Una tarea de la propia API revisa los encargos cada 10 segundos y los envía de uno en uno. Los informes no esperan a LEVIAIR: si está apagado, se siguen guardando.

**Qué contiene un ticket:** una referencia, el problema, el nombre que el administrador dio al equipo (*alias*) y la hora. Solo se nombran discos y servicios. No lleva el informe, identificadores internos, credenciales, direcciones IP, usuarios ni nombres DNS. Como el alias sí se envía, **no debe contener datos personales**.

### Cómo se evitan los duplicados

LEVIAIR no ofrece una clave para reconocer repeticiones. Si la respuesta se pierde, no se sabe si el ticket existe. Por eso el título lleva una referencia única, como `[KERASS-7H2K9M4XQ0PT]`:

1. El encargo se reserva y se guarda como «enviando» antes de contactar con LEVIAIR.
2. Si algo queda en duda, se esperan al menos 2 minutos, por si LEVIAIR estaba terminando.
3. Antes de repetir, se busca la referencia. Si está, se anota ese ticket. Solo se crea si LEVIAIR responde que no existe.

Si el proceso muere a mitad, la reserva caduca a los 2 minutos y 45 segundos y se sigue por el paso 3.

| Situación | Qué hace KERASS |
|---|---|
| El problema se resuelve antes del primer intento | Cancela el encargo |
| El problema se resuelve después | El envío sigue. KERASS no cierra ni comenta tickets |
| LEVIAIR no responde o da un error 5xx | Reintenta tras 1, 2, 4... minutos, hasta una hora |
| LEVIAIR pide esperar (429) | Respeta su plazo, con una hora como máximo |
| Rechaza el ticket | Lo marca como fallido, a la espera de una persona |
| Rechaza la cuenta | Pausa todos los envíos **al primer intento**: LEVIAIR bloquea la cuenta al quinto |
| Se alcanza el límite por hora, 2 si no se configura | Los demás esperan. Los dudosos también cuentan |
| La API arranca | Empieza en pausa hasta que [la reanude una persona](INTEGRACION-LEVIAIR.md#qué-impide-un-envío-no-deseado) |
| Se reanuda tras cualquier pausa | Lo anterior queda retenido: hay que revisarlo y autorizarlo |

### Configuración

| Variable de la API | Contenido |
|---|---|
| `Itsm__OrganizationId` | La única organización de KERASS que crea tickets |
| `Itsm__BaseAddress` | Dirección de la plataforma. Exige HTTPS, salvo dentro del mismo equipo o contenedor |
| `Itsm__Email` y `Itsm__Password` | Cuenta técnica |
| `Itsm__CategoryId` | Categoría de los tickets |
| `Itsm__MaxPerHour` | Opcional: tickets por hora, de 1 a 20. Por defecto, 2 |

`compose.itsm.yaml` las rellena con los datos de `deploy/.env`. Sin ninguna, hay incidencias pero no encargos. Con solo algunas, la API no arranca e indica cuál falta, sin mostrar valores. Al activarla, una incidencia crítica que siguiera abierta crea su encargo con el siguiente informe que la señale.

### El simulador

`server/tests/Kerass.LeviairSimulator` imita las cinco peticiones que usa KERASS: iniciar sesión, consultarla, buscar, leer el catálogo y crear. También provoca fallos: cortes, respuestas perdidas, lentas o ilegibles y sesiones caducadas. Está escrito leyendo el código de LEVIAIR. En 3B.2, las mismas pruebas dieron el mismo resultado [con el simulador y con la copia](PRUEBA-LEVIAIR.md). No forma parte de la imagen de la API.

## HTTPS

> Bloque 4A, implementado el 24 de diciembre de 2026 ([D-43](architecture/DECISIONS.md#d-43-identidad-y-credenciales-de-los-equipos)). **La API solo atiende HTTPS**, en `https://localhost:5443`. No hay puerto HTTP ni redirección: una redirección llegaría cuando la credencial ya se hubiera enviado sin cifrar. Un usuario de Windows que no confíe en el certificado no puede conectar.

**Qué hace un certificado.** Demuestra al cliente que habla con el servidor correcto. Este es *autofirmado*: ninguna entidad conocida lo respalda, así que cada equipo decide si confía en él. No hay que saltarse el error con opciones como `-k`: con ellas, cualquiera podría hacerse pasar por el servidor.

El servicio `certificate` lo crea al arrancar, si no existe, con `dotnet dev-certs` y sin red. La clave privada solo está en el volumen `kerass_certificates`; la API lo monta en solo lectura. Si falta el certificado, la API no arranca.

| Característica | Valor comprobado |
|---|---|
| Uso | Solo autenticación de servidor |
| ¿Autoridad certificadora? | **No**: no puede firmar otros certificados |
| Nombres | `localhost`, `127.0.0.1`, `::1` y los de desarrollo que añade .NET: `*.dev.localhost`, `*.dev.internal`, `host.docker.internal` y `host.containers.internal` |
| Validez | Un año: del 24 de diciembre de 2026 al 24 de diciembre de 2027. **No se renueva solo** |
| Clave y firma | RSA de 2.048 bits, SHA-256 |

### Confianza en Windows

> Instalada el 24 de diciembre de 2026 en el equipo de desarrollo, solo para el usuario actual. Si se crea otro certificado, hay que retirar este y confiar en el nuevo.

```powershell
# Ver el certificado y sus huellas, sin cambiar nada
powershell -ExecutionPolicy Bypass -File .\deploy\Set-KerassCertificate.ps1

# Confiar en él. Requiere la huella SHA-256 completa
powershell -ExecutionPolicy Bypass -File .\deploy\Set-KerassCertificate.ps1 -Action Install -Sha256 HUELLA

# Dejar de confiar
powershell -ExecutionPolicy Bypass -File .\deploy\Set-KerassCertificate.ps1 -Action Remove -Sha256 HUELLA
```

- **Dónde:** solo en `Cert:\CurrentUser\Root`, las raíces de confianza del usuario actual. No necesita administrador.
- **Qué:** solo la parte pública. El script se niega si el certificado es una autoridad, incluye la clave privada, no está vigente o contiene un nombre no previsto.
- **Retirada:** solo el certificado con esa huella. No necesita Docker, así que funciona aunque se borre KERASS. Conviene anotar la huella.
- **Si el script no estuviera disponible:** abrir `certmgr.msc`, entrar en *Entidades de certificación raíz de confianza*, *Certificados*, y eliminar `localhost` tras comprobar su huella.

### `localhost` o `127.0.0.1`

**En este equipo, la primera conexión a `localhost` tarda unos 2 segundos más.** No es HTTPS: ocurre igual con HTTP.

`localhost` tiene dos direcciones: `::1` (IPv6) y `127.0.0.1` (IPv4). Windows prueba primero la IPv6, donde KERASS no escucha a propósito, e insiste unos 2 segundos antes de rendirse. Después usa la IPv4, que responde en milisegundos. IPv6 no está averiado: un puerto IPv4 sin servicio tarda lo mismo.

| Medición, el 24 de diciembre de 2026 | `localhost` | `127.0.0.1` |
|---|---|---|
| PowerShell 5.1, un proceso por petición | 2,14 a 2,16 s | 0,10 a 0,12 s |
| `curl.exe` | 0,24 a 0,25 s | 0,01 a 0,02 s |
| PowerShell 5.1, siguientes peticiones del mismo proceso | 4 a 8 ms | 4 ms |

`curl.exe` pierde menos porque prueba la segunda dirección sin esperar a que falle la primera.

**Por eso el alta del agente usa `https://127.0.0.1:5443`** si no se indica otra dirección (D-49): cada ejecución es un proceso nuevo y perdería esos 2 segundos. El certificado también cubre `127.0.0.1`.

## Base de datos

> Entrega 3, completada y aprobada el 24 de diciembre de 2026. Decisiones en [D-42](architecture/DECISIONS.md#d-42-base-de-datos-y-aislamiento).

PostgreSQL 18 en un contenedor propio. Escriben en ella las rutas de alta e informes, la tarea de tickets y la herramienta de administración.

| Tabla | Contiene | Reglas que hace cumplir la base |
|---|---|---|
| `organizations` | Organizaciones | Nombre obligatorio |
| `devices` | Equipos | Cada uno, de una organización; `installation_id` no se repite dentro de ella |
| `reports` | Informes: unas columnas para buscar y el informe completo en `body` | Un solo informe por equipo e identificador; no puede apuntar a un equipo de otra organización; estado y huella con valores posibles |
| `enrollment_codes` | Códigos de alta, solo su huella | Uno abierto por equipo; 15 minutos y un solo uso |
| `agent_credentials` | Credenciales de los agentes, solo su huella | Una activa por equipo; revocar no tiene marcha atrás |
| `audit_log` | Qué cuenta hizo qué y cuándo | Solo se añaden filas |
| `incidents` | [Incidencias](#incidencias) | Una sola abierta por equipo, regla y objeto; una cerrada no se reabre |
| `device_status` | Último informe aplicado de cada equipo | Una fila por equipo |
| `tickets` | [Encargos](#tickets) de ticket | Uno por incidencia y referencia única |
| `itsm_status` | Esperas y pausas de los envíos | Una fila por organización, que nace en pausa; la API no puede reanudar |
| `ticket_releases` | Encargos retenidos que una persona ha autorizado | Uno por encargo; la API solo lo lee |
| `schema_migrations` | Qué migraciones se han aplicado | Solo la ve la cuenta propietaria |

Una **migración** es un cambio de estructura en un archivo numerado de `deploy/db/migrations/`. El servicio `migrate` aplica las que faltan, cada una entera o nada, y termina. Una migración aplicada no se modifica: se añade otra.

> **La base del usuario está al día, con `0001` a `0006`,** desde el [bloque 10C](#activación-del-kerass-real-bloque-10c-fases-1-a-3). `docker compose up` aplicaría cualquier migración nueva. Antes hacen falta una [copia de seguridad](#copias-de-seguridad) comprobada y autorización (D-44). Sin ella, no usar `up` en ese entorno.

### Aislamiento entre organizaciones y equipos

La **seguridad por filas** (RLS) hace que PostgreSQL oculte las filas ajenas aunque el programa olvide un filtro. Antes de cada operación, el programa indica en nombre de quién actúa:

1. Abre una **transacción**: un grupo de órdenes que se aplica entero o no se aplica.
2. Indica la organización y el equipo, **solo para esa transacción**.
3. Lee o escribe. La base compara cada fila con esos valores.
4. Confirma. Los valores desaparecen.

El paso 2 es importante porque las conexiones se reutilizan: si el valor durase más, la petición siguiente vería datos del equipo anterior. Si no se indica nada, no se ve ninguna fila.

| Cuenta | La usa | Puede |
|---|---|---|
| `kerass_owner` | `migrate` | Crear y cambiar tablas |
| `kerass_api` | La API | Leer su equipo, leer y añadir informes de ese equipo, y ejecutar las [dos funciones de identidad](#identidad-de-los-equipos). Seguir las incidencias de ese equipo y los encargos de su organización. Ni borrar, ni alterar informes o textos de tickets, ni cambiar tablas |
| `kerass_admin` | La [herramienta de administración](#herramienta-de-administración) | Listar las organizaciones y gestionar la indicada: consultar el estado de los equipos y sus informes, emitir y cancelar códigos, revocar credenciales, cerrar incidencias, reintentar tickets y leer la auditoría. Vaciar o borrar informes, no alterarlos |
| `postgres` | Solo la creación inicial | Todo: es la cuenta de superusuario de PostgreSQL |

Ninguna de las tres primeras puede saltarse la seguridad por filas, tampoco la propietaria.

> **Qué no evita.** RLS protege de errores del programa. Quien controlase por completo la API podría indicar otra organización, porque es la API quien dice en nombre de quién actúa.

### Identidad de los equipos

> Bloque 4B.1, implementado el 24 de diciembre de 2026 ([D-44](architecture/DECISIONS.md#d-44-base-de-datos-de-identidad-y-herramienta-administrativa)). Aplicado al entorno del usuario en el bloque 4B.4. La API lo usa desde el bloque 4C.

`0002_identity.sql` añade las tres tablas y dos funciones, que solo puede ejecutar `kerass_api`:

| Función | Recibe | Devuelve |
|---|---|---|
| `enroll_device` | Huella del código, `installation_id` y huella de la credencial nueva | Organización y equipo, o nada si el código no sirve |
| `authenticate_agent` | Huella de la credencial | Organización y equipo, o nada si no existe o está revocada |

- **Por qué funciones:** al presentar un secreto todavía no se sabe de qué organización es, y RLS no mostraría nada. Se ejecutan con los permisos de la propietaria (`SECURITY DEFINER`), pero sus políticas solo alcanzan el secreto presentado y su equipo.
- **Todo o nada:** el alta gasta el código, asocia la instalación, cambia la credencial y anota la auditoría en una sola orden. Si algo falla, no queda nada hecho.
- **En fila:** el alta bloquea primero la ficha del equipo. Las operaciones administrativas hacen lo mismo, para no cruzarse ni bloquearse entre sí.

### Herramienta de administración

> Bloques 4B.2 y 4B.3, implementados el 24 de diciembre de 2026. Disponible en el entorno del usuario desde el bloque 4B.4. Los códigos se canjean en la [ruta de alta](#alta-de-un-equipo).

Un programa de consola que se ejecuta en un contenedor y termina con la orden:

```powershell
docker compose -f deploy/compose.yaml run --rm --build admin device list --organization <id>
```

`--build` solo hace falta la primera vez o si cambia el código. Arranca la base de datos si está apagada.

> **La organización `Pruebas` permanece en la base del usuario.** Se creó en el bloque 4B.4, con el equipo `Puesto ficticio 1`; en el 4D se añadió `Puesto ficticio 2`, que recibió otra alta y un informe ficticio en la [prueba de la entrega 9](AGENTE-POWERSHELL.md#validación-contra-el-kerass-real). Son datos ficticios, sin accesos abiertos, y conservan sus entradas de auditoría. No se pueden borrar con la herramienta, porque la auditoría es inmutable.

| Orden | Qué hace |
|---|---|
| `organization create --name <nombre>` | Crea una organización y muestra su identificador |
| `organization list` | Lista todas las organizaciones |
| `device create --organization <id> --alias <puesto>` | Crea la ficha de un equipo |
| `device list --organization <id>` | Lista los equipos: sin alta, código pendiente, activo o revocado |
| `device enroll --organization <id> --device <id>` | Anula el código anterior y muestra uno nuevo, una sola vez |
| `device revoke --organization <id> --device <id>` | Quita el acceso y anula el código pendiente |
| `device status --organization <id>` | Muestra el [último estado](#consultar-el-estado-y-los-informes) de cada equipo |
| `report list --organization <id> --device <id> [--limit <1-500>]` | Lista los últimos informes recibidos, sin su contenido; 50 si no se indica otra cosa |
| `data status` | Cuenta los informes de cada organización y lo que borraría ahora una limpieza. No cambia nada |
| `data clean [--organization <id>]` | [Limpia](#conservación-y-limpieza) lo que ha superado su plazo, en todas las organizaciones o en una |
| `audit list --organization <id> [--limit <1-500>]` | Muestra lo último que se ha hecho; 50 entradas si no se indica otra cosa |
| `incident list --organization <id> [--limit <1-500>]` | Lista las incidencias |
| `incident close --organization <id> --incident <id>` | Cierra una a mano y cancela su encargo si no se había intentado |
| `ticket list --organization <id> [--limit <1-500>]` | Lista los encargos y su estado |
| `ticket show --organization <id> --ticket <id>` | Muestra el texto que se enviaría |
| `ticket release --organization <id> --ticket <id>` | Autoriza un encargo retenido |
| `ticket retry --organization <id> --ticket <id>` | Vuelve a intentar uno fallido. Antes lo busca |
| `itsm check` | Comprueba conexión, cuenta y categoría sin crear nada. [Se ejecuta con otro servicio](INTEGRACION-LEVIAIR.md#uso-diario) |
| `itsm pause --organization <id>` | Detiene los envíos |
| `itsm status --organization <id>` | Muestra si los envíos están activos, en espera o en pausa |
| `itsm resume --organization <id>` | Reanuda los envíos; lo acumulado queda retenido |

| Código de salida | Significa |
|---|---|
| 0 | Hecho |
| 1 | Rechazado: no existe o no se permite |
| 2 | Orden mal escrita |
| 3 | Base de datos no disponible, ocupada o sin migrar. En `itsm check`, LEVIAIR no disponible |

- **El código de alta no se guarda en ningún sitio.** La base recibe solo su huella y Docker no conserva la salida. Sí queda en la ventana de la terminal, y en la transcripción de PowerShell si está activada: conviene cerrarla después.
- **No se puede redirigir:** si la salida va a un archivo o a otro programa, `device enroll` se niega antes de crear el código.
- **Sin pistas:** un equipo de otra organización y uno que no existe reciben la misma respuesta. Los errores no repiten lo escrito ni los mensajes de PostgreSQL.

#### Consultar el estado y los informes

> Implementado el 25 de diciembre de 2026 (D-51), probado en una base desechable y [comprobado en la real](#en-la-base-real), con datos ficticios.

`device status` responde a «¿cómo está cada equipo?». Ejemplo ficticio:

```text
ID                                    ÚLTIMO ESTADO  HORA DEL INFORME (UTC)  RECIBIDO (UTC)       INCIDENCIAS ABIERTAS  ALIAS
11111111-1111-4111-8111-111111111111  correcto       2026-12-25 10:00:00     2026-12-25 10:00:04  0                     Recepción 1
22222222-2222-4222-8222-222222222222  sin informes   -                       -                    0                     Recepción 2
```

`report list` responde a «¿qué ha enviado este equipo?», del último recibido al más antiguo:

| Columna | Qué indica |
|---|---|
| `HORA DEL EQUIPO` | La que escribió el agente, sin corregir |
| `RECIBIDO` | Cuándo llegó, según la base de datos |
| `HORA FIABLE` | `no` si la hora del equipo está más de 5 minutos en el futuro o más de 25 horas en el pasado. Entonces [cuenta la de recepción](#incidencias) |
| `ACTUAL` | `sí` en el informe que fija el último estado |

- **El último recibido no siempre es el actual.** Un informe atrasado sale el primero de la lista, pero no cambia el estado.
- **«Correcto» describe el último informe, no este momento.** Conviene mirar su hora: un equipo apagado conserva el último estado. Tampoco implica que no haya incidencias: hacen falta dos informes correctos para cerrarlas.
- **Solo leen.** La base rechaza cualquier cambio durante la consulta. No esperan a quien esté guardando ni dejan entrada en la auditoría.
- **No muestran** el contenido del informe, su huella ni el identificador de la instalación.

### Guardar un informe

`ReportStore`, en `Kerass.Storage`, guarda un informe ya validado. Recibe la huella de la credencial y la comprueba en la misma transacción.

| Resultado | Cuándo |
|---|---|
| `Saved` | Es nuevo |
| `AlreadySaved` | Ya estaba, con los mismos bytes: el agente lo ha reenviado |
| `Conflict` | Mismo identificador con otro contenido. Se conserva el primero |
| `NotAuthorized` | La credencial no existe o está revocada |
| `OtherInstallation` | El informe es de una instalación distinta de la dada de alta |

Para distinguir un reenvío de un conflicto se guarda una **huella** SHA-256 de los bytes recibidos. No se pregunta antes si existe: dos envíos simultáneos recibirían ambos un «no». Se intenta insertar y la clave única decide.

### Conservación y limpieza

| Dato | Plazo |
|---|---|
| Contenido del informe (`body`) | 7 días, salvo el último informe de cada equipo |
| Resto de la fila | 30 días, para reconocer reenvíos. También se conserva el último |
| Auditoría | 1 año |
| Incidencias, tickets, equipos y códigos de alta | No se borran |

**Nada se borra solo.** Lo hace una persona con `data clean` o, mejor, con el [script de mantenimiento](#copias-de-seguridad), que antes hace una copia y la comprueba. Se puede [programar](#mantenimiento-programado), pero la tarea no está instalada.

- **Los plazos los impone PostgreSQL,** con políticas de RLS (`0006_retention.sql`). Aunque la herramienta tuviera un error, no podría borrar un informe reciente, el último de un equipo ni una entrada de auditoría de menos de un año.
- **El «último» es el que fija el estado del equipo,** no el último que llegó: uno atrasado puede llegar después. Si no se sabe cuál es, no se toca ninguno.
- **Cuenta la hora de recepción.** La del equipo puede estar mal.
- **La API sigue sin poder borrar nada.**
- **Se puede interrumpir y repetir.** Trabaja en tandas de 1.000 filas, y cada una se confirma entera o no se hace.
- **Queda anotada** como `data.cleaned` en la auditoría, una vez por limpieza y solo si ha cambiado algo.
- **No reduce el tamaño de la base:** deja sitio libre dentro, que ocupan los informes siguientes.

```bash
docker compose -f deploy/compose.yaml run --rm --no-deps admin data status
```

> Necesita `0006` y una imagen de la herramienta creada después. El entorno del usuario tiene las dos desde el [bloque 10C](#activación-del-kerass-real-bloque-10c-fases-1-a-3), pero la limpieza no se ha usado en él.

### Copias de seguridad

`deploy/Invoke-KerassMaintenance.ps1` hace una copia y la comprueba. Necesita la base en marcha y no la arranca.

```powershell
# Copiar y comprobar
powershell -ExecutionPolicy Bypass -File .\deploy\Invoke-KerassMaintenance.ps1

# Además, si la copia es correcta, limpiar lo que ha superado su plazo
powershell -ExecutionPolicy Bypass -File .\deploy\Invoke-KerassMaintenance.ps1 -Clean

# Volver a comprobar la última copia, o la que se indique con -Path. No necesita KERASS en marcha
powershell -ExecutionPolicy Bypass -File .\deploy\Test-KerassBackup.ps1
```

1. Comprueba el espacio libre: tres veces el tamaño de la base y 2 GB más.
2. Copia la base mientras funciona y anota, en un `.json`, cuántas filas tiene cada tabla y su huella. Los dos salen del mismo instante, aunque lleguen informes.
3. Restaura la copia en un PostgreSQL nuevo, vacío y sin red, y compara estructura, permisos y datos. Después lo retira.
4. Conserva las siete últimas copias automáticas.
5. Solo entonces, y solo con `-Clean`, limpia. **Si algo anterior falla, no se borra ningún dato de la base.**

Termina con código 0 si todo ha ido bien y 1 si no. No pregunta nada.

- **Dónde están:** en `%LOCALAPPDATA%\KERASS-backups\automaticas`. Solo pueden abrir la carpeta el usuario, los administradores y el sistema. No admite una carpeta dentro de un repositorio.
- **Solo retira copias suyas:** las que tienen su nombre exacto y su `.json`. Las hechas a mano, en la carpeta de arriba, no las toca.
- **El registro,** `mantenimiento.log`, guarda fecha, operación, resultado y cifras. No incluye rutas, identificadores ni contenido.
- **Si se interrumpe,** la copia a medias termina en `.partial` y no cuenta. La siguiente ejecución la retira.
- **No van cifradas,** y contienen los informes. **No incluyen las contraseñas de las cuentas:** están en `deploy/.env`.
- **Están en el mismo disco:** protegen de un error o de una migración fallida, no de una avería del equipo.

**Recuperar KERASS a partir de una copia no está automatizado.** Se hace a mano, siempre en un volumen nuevo y con autorización: [procedimiento](#restaurar-una-copia-en-un-volumen-nuevo).

Antes de aplicar una migración, también se puede copiar a mano desde Git Bash. PowerShell 5.1 estropea los archivos binarios al redirigirlos:

```bash
docker exec kerass-db-1 pg_dump -U postgres -d kerass -Fc > "$(cygpath "$LOCALAPPDATA")/KERASS-backups/kerass-$(date +%Y%m%d-%H%M%S).dump"
```

Una copia sin restaurar no está comprobada.

### Activar `0006` y volver atrás

> **Procedimiento ensayado el 25 de diciembre de 2026 con bases y volúmenes desechables** ([resultados](#activación-limpieza-y-recuperación-ensayo-de-10c)). **La activación se hizo en el KERASS real el 26 de diciembre de 2026** ([resultados](#activación-del-kerass-real-bloque-10c-fases-1-a-3)); la vuelta atrás, no, porque no hizo falta. Cada uso exige autorización expresa. Los nombres de abajo son los reales; el ensayo usó otros.

**Prohibido, también en una emergencia:**

| Qué | Por qué |
|---|---|
| `docker compose down -v`, `docker volume rm` o `docker volume prune` | Borran los datos |
| `docker compose up` sin `--no-deps` y sin indicar un solo servicio | Recrea lo demás y aplica las migraciones pendientes |
| `pg_restore` sobre una base que ya tiene datos | No es para eso: ver [qué hace en cada caso](#qué-hace-pg_restore-en-cada-caso) |
| `pg_restore --clean` | **Borra y sustituye los datos sin preguntar** |
| `pg_restore` sin `--exit-on-error --single-transaction` | **Puede mezclar dos bases** |

#### Antes de activar

1. **Etiquetar las imágenes actuales.** Al crear las nuevas, las antiguas pierden su nombre y Docker puede eliminarlas:

   ```bash
   docker tag kerass-api:dev kerass-api:antes-10c
   docker tag kerass-admin:dev kerass-admin:antes-10c
   docker images --no-trunc | grep antes-10c   # Deben aparecer las dos
   ```

2. **Con la API detenida y la base en marcha, hacer una copia comprobada** con `Invoke-KerassMaintenance.ps1`, sin `-Clean`. Así nada llega después de la copia.
3. **Guardarla fuera de la rotación.** En `automaticas` solo quedan las siete últimas: con una al día, desaparecería en una semana. Copiar los dos archivos, `.dump` y `.json`, **sin cambiarles el nombre**. En PowerShell, con el nombre que haya mostrado el script:

   ```powershell
   $copias = "$env:LOCALAPPDATA\KERASS-backups"
   New-Item -ItemType Directory "$copias\antes-10c"
   Copy-Item "$copias\automaticas\kerass-auto-AAAAMMDD-HHMMSS.*" "$copias\antes-10c"
   powershell -ExecutionPolicy Bypass -File .\deploy\Test-KerassBackup.ps1 -Path "$copias\antes-10c\kerass-auto-AAAAMMDD-HHMMSS.dump"
   ```

#### Activar

De uno en uno. **Si algo falla, no seguir.** Si falla `migrate`, la base se queda como estaba: cada migración se aplica entera o no se aplica.

```bash
docker compose -f deploy/compose.yaml --profile admin build api admin
docker compose -f deploy/compose.yaml up -d --no-build --no-deps db        # Mismo volumen; añade el reinicio automático
docker compose -f deploy/compose.yaml run --rm --no-deps migrate           # Aplica 0006
docker compose -f deploy/compose.yaml up -d --no-build --no-deps api
```

Antes de `migrate`, esperar a que `docker ps` muestre la base como `healthy`. Después, comprobar el estado y hacer otra copia, todavía sin `-Clean`.

#### Qué recuperación elegir

| Problema | Qué hacer | Qué se pierde |
|---|---|---|
| Falla la API o la herramienta nuevas, y los datos están bien | [Volver a la imagen antigua](#recuperar-la-imagen-antigua-sobre-0006), sin tocar la base | Ningún dato. Se vuelve a la API que en un caso responde 500 en vez de 503, y sin limpieza |
| Los datos o la estructura están mal | [Restaurar una copia en un volumen nuevo](#restaurar-una-copia-en-un-volumen-nuevo) | **Todo lo posterior a la copia** |

Lo posterior a la copia incluye informes, incidencias, tickets, auditoría, equipos nuevos y altas. Consecuencias, deducidas del diseño y no ensayadas:

- **Un equipo dado de alta después** ya no existe en la base: necesita ficha y alta nuevas.
- **Una credencial revocada después vuelve a funcionar.** Hay que revocarla otra vez antes de arrancar la API.
- **Un informe ya aceptado no se reenvía:** el agente lo retiró de su cola. Los que sigan en ella, hasta 24 horas, sí llegarán.
- **Un ticket enviado después** existiría en LEVIAIR sin constar en KERASS. No reanudar el envío sin revisarlo.

El volumen anterior no se borra, así que esos datos se pueden consultar más tarde.

#### Recuperar la imagen antigua sobre `0006`

La API y la herramienta antiguas funcionan con `0006`. No existe una migración inversa ni hace falta.

```bash
docker tag kerass-api:dev kerass-api:despues-10c       # Conserva las nuevas para estudiarlas
docker tag kerass-admin:dev kerass-admin:despues-10c
docker tag kerass-api:antes-10c kerass-api:dev
docker tag kerass-admin:antes-10c kerass-admin:dev
docker compose -f deploy/compose.yaml up -d --no-build --no-deps api
```

Sin `--no-build`, Compose podría volver a crear la imagen nueva.

#### Restaurar una copia en un volumen nuevo

**Nunca se restaura encima de la base existente.** Se crea otra vacía y la anterior queda detenida e intacta. Sirve para volver a `0005`, con la copia de antes de migrar, o para quedarse en `0006`, con una posterior. Las órdenes de Docker van en **Git Bash**: PowerShell 5.1 estropea los archivos binarios al redirigirlos.

1. **Comprobar la copia** con `Test-KerassBackup.ps1 -Path`, como arriba. **Es obligatorio:** `pg_restore` no siempre detecta un archivo alterado.
2. **Detener la API y la base:**

   ```bash
   docker stop kerass-api-1 kerass-db-1
   ```

3. **Elegir las imágenes.** Para volver a `0005`, recuperar las antiguas con las cuatro órdenes `docker tag` anteriores. La limpieza nueva no funciona con `0005`.
4. **Indicar el volumen nuevo** en un archivo aparte, sin cambiar `compose.yaml`. El nombre no puede existir: comprobarlo antes con `docker volume ls`.

   ```bash
   carpeta="$(cygpath -m "$LOCALAPPDATA")/KERASS-backups"
   printf 'volumes:\n  database:\n    name: kerass_database_recuperada\n' > "$carpeta/recuperacion.yaml"
   docker compose -f deploy/compose.yaml -f "$carpeta/recuperacion.yaml" up -d --no-build --no-deps db
   ```

   La base se crea vacía, con sus cuentas y las contraseñas de `deploy/.env`. Compose avisa de que no toca el volumen anterior: es lo esperado.
5. **Confirmar el volumen y que está vacía.** Debe mostrar `kerass_database_recuperada` y `0`. **Con cualquier otra cosa, parar:**

   ```bash
   docker inspect -f '{{range .Mounts}}{{if eq .Type "volume"}}{{.Name}}{{end}}{{end}}' kerass-db-1
   docker exec kerass-db-1 psql -XtA -U postgres -d kerass -c "SELECT count(*) FROM pg_class WHERE relnamespace = 'public'::regnamespace"
   ```

6. **Restaurar.** Tiene que terminar con código 0:

   ```bash
   docker exec -i kerass-db-1 pg_restore -U postgres -d kerass --exit-on-error --single-transaction < "$carpeta/antes-10c/kerass-auto-AAAAMMDD-HHMMSS.dump"; echo "código $?"
   ```

7. **[Verificar la integridad](#verificar-después-de-recuperar)** antes de arrancar la API, y volver a revocar lo que haga falta.
8. **Arrancar solo la API,** con los dos archivos:

   ```bash
   docker compose -f deploy/compose.yaml -f "$carpeta/recuperacion.yaml" up -d --no-build --no-deps api
   ```

> **Mientras se use el volumen nuevo, todo `docker compose up` necesita los dos `-f`.** Sin `recuperacion.yaml`, Compose recrearía la base sobre el volumen anterior. `Switch-KerassService.ps1` no recrea nada: arranca los contenedores que ya existen.

Si se ha vuelto a `0005`, no ejecutar `migrate`: aplicaría `0006` otra vez.

#### Verificar después de recuperar

**Con la API todavía detenida,** hacer una copia de la base recuperada con `Invoke-KerassMaintenance.ps1`, sin `-Clean`, y comparar los dos resúmenes. Contienen el número de filas y la huella de cada tabla, las secuencias y la huella de la estructura, con permisos y políticas:

```powershell
$a = (Get-Content -Raw "$env:LOCALAPPDATA\KERASS-backups\antes-10c\kerass-auto-AAAAMMDD-HHMMSS.json" | ConvertFrom-Json).content
$b = (Get-Content -Raw "$env:LOCALAPPDATA\KERASS-backups\automaticas\kerass-auto-AAAAMMDD-HHMMSS.json" | ConvertFrom-Json).content
if (Compare-Object $a $b) { 'DISTINTAS: no arrancar la API' } else { 'IGUALES' }
```

Después de arrancar la API:

1. `Get-KerassStatus.ps1`. Si se ha vuelto a `0005`, avisará de que falta una migración: es lo esperado.
2. `device status` e `itsm status` en la herramienta: los equipos son los de la copia y el envío de tickets sigue en pausa.
3. Conservar el volumen anterior, las imágenes `antes-10c` y las copias hasta decidir, con autorización, qué se retira.

#### Qué hace `pg_restore` en cada caso

Con las dos opciones obligatorias, `--exit-on-error --single-transaction`:

| Destino o copia | Resultado comprobado | Qué hacer |
|---|---|---|
| Base vacía con las cuentas de KERASS | Restaura todo, idéntico | Verificar |
| Base de KERASS con datos | Rechaza: `already exists`. Queda intacta | Usar un volumen nuevo |
| Estructura más antigua, o una tabla ajena con el mismo nombre | Rechaza: `already exists`. Queda intacta | Usar un volumen nuevo |
| Servidor sin las cuentas | Rechaza: `role "kerass_owner" does not exist`. No crea nada | Crear la base con `deploy/db/init/`, como hace Compose |
| Base con tablas ajenas de **otros** nombres | **La acepta sin avisar,** y las tablas ajenas se quedan junto a las de KERASS | Por eso se comprueba antes que esté vacía |
| Copia cortada | La rechaza y no crea nada | Usar otra copia |
| Copia con un byte cambiado | **A veces la acepta:** 5 de 24 en el ensayo | Por eso se comprueba antes con `Test-KerassBackup.ps1`, que rechazó esas cinco |

Los mensajes de `pg_restore` están en inglés y no dicen cómo seguir: para eso está la tabla. KERASS **no tiene un script de restauración**. `Invoke-KerassMaintenance.ps1` y `Test-KerassBackup.ps1` solo restauran en bases de prueba que crean y retiran ellos.

### Contraseñas

`New-KerassEnv.ps1` crea `deploy/.env` con valores aleatorios y no los muestra. Solo pueden abrirlo el usuario que lo crea, los administradores y el sistema. Git no lo incluye. Si el archivo se pierde, los datos siguen en su volumen, pero habrá que asignar contraseñas nuevas a las cuentas. Las que aparecen en `compose.yaml` son de la base de pruebas, que vive en memoria y no contiene nada.

## Operación

> Bloque 10A, implementado y probado con contenedores desechables el 25 de diciembre de 2026 ([D-55](architecture/DECISIONS.md#d-55-estado-mantenimiento-programado-y-agente-desatendido)). La política de reinicio está aplicada a los contenedores reales desde el [bloque 10C](#activación-del-kerass-real-bloque-10c-fases-1-a-3). La tarea de mantenimiento está [instalada](#instalación-de-la-tarea-de-mantenimiento), sin limpieza. [Qué falta activar](#qué-hay-que-activar-a-mano).

### Ver el estado

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy\Get-KerassStatus.ps1
```

Comprueba Docker, PostgreSQL, la API (`/health/live` y `/health/ready`), el certificado, la última copia, el espacio y las tareas de Windows. **Solo lee:** no arranca, detiene ni cambia nada, y solo consulta los contenedores de KERASS.

| Última línea | Código | Significado |
|---|---|---|
| `CORRECTO` | 0 | Todo responde |
| `CORRECTO, con avisos` | 3 | Funciona, pero hay algo que atender |
| `DETENIDO` | 2 | La base o la API se detuvieron con normalidad |
| `NO DISPONIBLE` | 1 | Algo que debería funcionar no lo hace |

Avisa si el certificado caduca en 30 días o menos, si la última copia válida tiene dos días o más, si quedan menos de 10 GB, si faltan migraciones o si una tarea falta, está repetida, desactivada o falló.

Con `-Notify` muestra además una notificación de Windows. Repite el mismo aviso como mucho cada 12 horas y no molesta si KERASS está detenido con normalidad. Si Windows no puede mostrarla, lo dice y lo anota en `mantenimiento.log`. En PowerShell 7 no hay notificaciones.

> **Hoy no se ve ninguna en el equipo de desarrollo:** el usuario tiene las notificaciones de Windows desactivadas. Mientras siga así, hay que mirar `Get-KerassStatus.ps1` de vez en cuando. [Detalle](#instalación-de-la-tarea-de-mantenimiento).

### Arranque, parada y reinicio

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy\Switch-KerassService.ps1 -Action Start
powershell -ExecutionPolicy Bypass -File .\deploy\Switch-KerassService.ps1 -Action Stop
```

Arranca o detiene los contenedores **que ya existen**: no los crea, no aplica migraciones y no toca LEVIAIR ni su proxy. La API empieza siempre con los tickets en pausa.

> **`docker compose up` no sirve para arrancar:** aplica las migraciones pendientes.

En `compose.yaml`, solo `db` y `api` tienen `restart: unless-stopped`: Docker las reinicia si se caen o al volver a abrirlo, salvo que se detuvieran a mano. Docker reinicia el contenedor que ya existe, sin ejecutar `migrate`.

### Mantenimiento programado

`Invoke-KerassMaintenance.ps1 -IfDue` solo hace lo que toque: una [copia](#copias-de-seguridad) si la última válida tiene 20 horas o más y, con `-Clean`, una limpieza si han pasado las mismas desde la anterior. Se puede ejecutar cada hora: si algo falla, la siguiente vez lo reintenta. Para limpiar sin copiar exige una copia propia, comprobada, intacta y de menos de 20 horas.

`Install-KerassMaintenanceTask.ps1` prepara la tarea. **Sin opciones solo valida y muestra lo que haría:**

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy\Install-KerassMaintenanceTask.ps1
```

| Aspecto | Valor |
|---|---|
| Nombre | `\KERASS\Mantenimiento` |
| Cuenta | La del usuario, sin contraseña y sin elevar. Docker Desktop depende de su sesión: **solo funciona con la sesión iniciada** |
| Frecuencia | Cada hora, nunca dos a la vez, con un máximo de 2 horas |
| Qué hace | El mantenimiento con `-IfDue` y, después, el estado con `-Notify` |
| Limpieza | Solo si se instala con `-Clean`, que necesita `0006` y la imagen actual de la herramienta |

No arranca Docker ni KERASS.

| Orden | Qué hace |
|---|---|
| Sin opciones | Valida: muestra la tarea y lo que impide instalarla. No cambia nada |
| `-Action Status` | Compara la tarea instalada con la prevista y muestra si limpia, cómo terminó y las últimas líneas del registro. Solo lee. Termina con 0 si está bien, 1 si hay algo que revisar y 2 si no está instalada |
| `-Action Install` | Pide confirmación, la crea y comprueba lo que ha guardado Windows. Si no es lo previsto, la retira |
| `-Action Remove` | Pide confirmación y retira solo esa tarea. Se niega si está en marcha. Conserva copias, registro y datos |

`Status` detecta si alguien ha cambiado los scripts que ejecuta, sus opciones, la cuenta, los permisos, la frecuencia o los límites, y si está desactivada o repetida.

**Para que no borre por accidente:** sin `-Clean`, la tarea solo copia. Con `-Clean`, el instalador lo avisa al validar y al confirmar, y se niega si la base no está en marcha y al día. Después, cada limpieza exige una copia comprobada, y los plazos los decide la base.

**Si algo falla:**

| Situación | Qué ocurre |
|---|---|
| Docker cerrado, KERASS detenido, sin espacio o copia dañada | No limpia ni arranca nada, anota el motivo en `mantenimiento.log` y lo reintenta una hora después |
| La API no responde | La copia no la necesita y se hace igual. El segundo paso avisa |
| Hay otra copia o comprobación en marcha | No hace nada ni lo anota: no es una avería. Se reintenta una hora después |
| Otras cuentas pueden abrir la carpeta de copias | Se niega a copiar y **no escribe en ella**: lo dice con una notificación en cada ejecución, y también `Get-KerassStatus.ps1` |

**La tarea conserva solo las siete últimas copias automáticas.** Las dos que hay que guardar están fuera de la rotación: la previa a 10C, en `antes-10c`, y la posterior a `0006`, en `posterior-0006`.

**Se niega a instalarse si otras cuentas pueden modificar los scripts,** porque ejecutarían lo que quisieran con la del usuario. Ocurría en el equipo de desarrollo: la carpeta del repositorio heredaba el permiso de modificación para `Usuarios`. Se corrigió así, desde esa carpeta, el 26 de diciembre de 2026:

```powershell
icacls . /inheritance:d
icacls . /remove:g *S-1-5-32-545 *S-1-5-11
```

La primera orden convierte los permisos heredados en propios; la segunda retira los de `Usuarios` y `Usuarios autenticados`. Después hay que repetir la validación.

### Averías

| Qué dice el estado | Qué hacer |
|---|---|
| Docker no responde | Abrir Docker Desktop y esperar. Al abrirlo arrancan también los contenedores de LEVIAIR |
| `DETENIDO` | `Switch-KerassService.ps1 -Action Start` |
| PostgreSQL o la API se han cerrado por un error | Mirar el espacio libre y `docker logs --tail 50 kerass-db-1` o `kerass-api-1`. Después, arrancar |
| `/health/live` responde y `/health/ready` no | La API funciona, pero no llega a la base: mirar PostgreSQL |
| Hay más de un contenedor, o no se ha creado | No borrar nada. Revisarlo antes con `docker ps -a` |
| Migraciones sin aplicar | No es lo esperado hoy: el entorno real está al día. Aplicarlas exige autorización y una copia comprobada |
| Certificado que caduca o en el que Windows no confía | Ver [HTTPS](#https). Instalar otro exige autorización |
| La copia o la limpieza fallaron | El motivo está en `mantenimiento.log`. Con la tarea instalada, se reintenta en la siguiente ejecución |
| Otras cuentas pueden abrir la carpeta de copias | Retirarles el permiso. Hasta entonces no se hacen copias nuevas |
| La tarea no es la prevista | `Install-KerassMaintenanceTask.ps1 -Action Status` dice en qué cambia. Retirarla y volver a instalarla |
| Poco espacio | Liberarlo antes de copiar. No borrar volúmenes ni copias a ciegas |

Mientras KERASS no responde, los agentes conservan sus informes hasta 24 horas y los envían después.

**Para detener el mantenimiento,** desactivar la tarea en el Programador de tareas o retirarla con `-Action Remove`. **Para recuperar datos o volver a la versión anterior,** ver [Activar `0006` y volver atrás](#activar-0006-y-volver-atrás): no está automatizado y necesita autorización.

### Qué hay que activar a mano

Los cuatro primeros pasos están hechos: la [activación](#activación-del-kerass-real-bloque-10c-fases-1-a-3) y la [tarea](#instalación-de-la-tarea-de-mantenimiento). Lo demás exige autorización expresa:

1. **Hecho:** corregir los permisos de la carpeta del repositorio.
2. **Hecho,** al recrear los contenedores en el paso 3: el reinicio de la base y la API.
3. **Hecho:** las imágenes nuevas de la API y la herramienta y `0006`, con una copia comprobada, según el [procedimiento ensayado](#activar-0006-y-volver-atrás).
4. **Hecho:** instalar la tarea de mantenimiento, sin `-Clean`.
5. Decidir si Docker Desktop se abre al iniciar sesión. Hoy no lo hace.
6. Decidir si se activan las notificaciones de Windows.

## Cómo está organizado

```mermaid
flowchart LR
    W["Windows<br/>127.0.0.1:5443"] -->|"HTTPS"| A["Contenedor api<br/>puerto 8443"]
    C --> B[("Contenedor db<br/>sin puerto")]
    M["Contenedor migrate"] --> B
    T["Contenedor tests<br/>red interna"] -.->|"API en memoria"| C["Kerass.Api"]
    A --> C
    C --> V
    T -.->|"llama directamente"| V["Kerass.Core"]
    T -.->|"solo lectura"| K[("contracts/")]
    K -->|"esquema, al compilar"| V
    T -.->|"Kerass.Storage"| E[("Contenedor tests-db<br/>en memoria")]
```

| Archivo | Función |
|---|---|
| `server/Kerass.Server.slnx` | La *solución*: agrupa los proyectos |
| `server/global.json` | Fija la versión del SDK de .NET |
| `server/Directory.Build.props` | Ajustes comunes; los avisos del compilador cuentan como errores |
| `server/src/Kerass.Api/Program.cs` | Punto de entrada: prepara la aplicación |
| `server/src/Kerass.Api/Enrollment.cs` | Ruta de alta |
| `server/src/Kerass.Api/ReportReception.cs` | Ruta de informes |
| `server/src/Kerass.Api/AgentRequest.cs` | Lo común a las dos: respuesta, registro, fallos y lectura de la credencial |
| `server/src/Kerass.Api/AgentLimits.cs` | Valores de los límites y cupo de cada equipo |
| `server/src/Kerass.Api/AgentServices.cs` | Conexión de las rutas con el validador y la base |
| `server/src/Kerass.Api/Tickets.cs` | [Envío de tickets](#tickets): tarea de fondo |
| `server/src/Kerass.Api/RequestBody.cs` | Lectura del cuerpo con límite de tamaño y de tiempo |
| `server/src/Kerass.Api/ValidationGate.cs` | Cuántos informes se validan a la vez |
| `server/src/Kerass.Api/HttpError.cs` | Todos los errores HTTP, en un solo lugar |
| `server/src/Kerass.Api/DatabaseCheck.cs` | Comprobación de la base para `/health/ready` |
| `server/src/Kerass.Api/appsettings.json` | Configuración: nombres admitidos y detalle de los registros |
| `server/src/Kerass.Core/` | [Validador](#kerasscore-el-validador) de informes, reglas de las incidencias y texto de los tickets, sin HTTP ni base de datos |
| `server/src/Kerass.Itsm/` | Configuración y comunicación con LEVIAIR, tras una interfaz que permite añadir otra plataforma |
| `server/src/Kerass.Storage/` | Acceso a PostgreSQL: alta y autenticación, [guardado](#guardar-un-informe) de informes, seguimiento de incidencias, cola de tickets, operaciones administrativas y secretos |
| `server/src/Kerass.Admin/` | [Herramienta de administración](#herramienta-de-administración): interpreta las órdenes y muestra el resultado |
| `server/tests/Kerass.IntegrationTests/` | Pruebas de la API y de la base de datos |
| `server/tests/Kerass.LeviairSimulator/` | [Simulador](#el-simulador) de LEVIAIR |
| `server/tests/Kerass.UnitTests/` | Pruebas del [contrato](CONTRATO.md#pruebas) y de `Kerass.Core`, sin API |
| `server/Dockerfile` | Cómo se crean las imágenes |
| `server/.dockerignore` | Qué no se copia a ellas |
| `deploy/compose.yaml` | Cómo se ejecutan los contenedores |
| `deploy/compose.itsm.yaml` e `itsm/` | [Conexión con LEVIAIR](INTEGRACION-LEVIAIR.md), desactivada: proxy y su certificado |
| `deploy/Set-KerassItsm.ps1` | Guarda la cuenta de LEVIAIR en `deploy/.env` sin mostrarla |
| `deploy/Invoke-KerassMaintenance.ps1`, `Test-KerassBackup.ps1` y `Kerass.Backup.psm1` | [Copias](#copias-de-seguridad) y limpieza |
| `deploy/Get-KerassStatus.ps1`, `Switch-KerassService.ps1`, `Install-KerassMaintenanceTask.ps1` y `Kerass.Operations.psm1` | [Operación](#operación): estado, arranque y parada, y tarea programada, que se puede instalar, consultar y retirar |
| `deploy/maintenance-test/` | Pruebas desechables de lo anterior |
| `deploy/agent-test/` | [Pruebas del alta y del envío](AGENTE-POWERSHELL.md#cómo-repetirlas) desde el agente, con una base desechable. Para PowerShell 7, sin red y con una API imitada |
| `server/create-certificate.sh` | Creación del [certificado de desarrollo](#https) |
| `deploy/Set-KerassCertificate.ps1` | [Confianza de Windows](#confianza-en-windows) en el certificado |
| `deploy/New-KerassEnv.ps1` y `.env.example` | Contraseñas locales |
| `deploy/db/init/` | Creación de las cuentas y de la base, una sola vez |
| `deploy/db/migrate.sh` y `migrations/` | Migraciones |
| `deploy/db/tests/` | Base de prueba con datos anteriores, para comprobar la actualización |

`Program.cs` tiene las dos partes de cualquier aplicación ASP.NET Core: primero se registran los **servicios** que necesita y después se definen las **rutas** que atiende.

**Separación:** `Kerass.Api` se ocupa de HTTP; `Kerass.Core`, de las reglas; `Kerass.Storage`, de PostgreSQL; y `Kerass.Itsm`, de la plataforma de tickets. Así las reglas no dependen de la web ni de la base de datos. La API entrega los bytes sin interpretarlos y traduce el resultado a HTTP.

### Kerass.Core: el validador

> Bloque 2B, completado y aprobado el 24 de diciembre de 2026. El servicio lo usa desde el bloque 2C.

Recibe los bytes de un informe y devuelve una lista de errores, vacía si es válido. Va de lo más barato a lo más caro y, si un paso falla, no ejecuta los siguientes:

| Paso | Comprueba | Categoría del error |
|---|---|---|
| 1. Tamaño | 256 KB como máximo, antes de leer el contenido | `TooLarge` |
| 2. JSON | Bien escrito, UTF-8 válido, sin claves repetidas ni contenido adicional, y 8 niveles como máximo | `Json` |
| 3. Versión | La del contrato | `Version` |
| 4. Listas | 200 comprobaciones y 200 hallazgos como máximo | `Limit` |
| 5. Esquema | Todo lo que define `contracts/report.schema.json` | `Contract` |
| 6. Significado | Que la fecha exista y que los números quepan en los tipos de .NET | `Semantic` |

**Cómo se cuentan los niveles.** Cada objeto o lista abierto suma uno, y el informe es el primero. Los valores simples no cuentan. Un informe normal tiene cuatro: informe, `checks`, comprobación y `values`.

**Una sola fuente de verdad.** Las reglas no están repetidas en C#. El esquema se incrusta en la biblioteca al compilar, y `ContractSchema.cs` lo interpreta. Es un intérprete limitado: solo entiende las construcciones que usa nuestro esquema y, ante cualquier otra, **falla al cargar** en lugar de ignorarla.

**Expresiones regulares.** Las de JSON Schema son las de JavaScript, que no coinciden del todo con las de .NET. Por eso solo se admite una gramática pequeña que significa lo mismo en ambas: caracteres corrientes, `\.` y listas como `[a-z]`, con `+`, `{n}` o `{n,m}`, de principio a fin del texto. Cualquier otra cosa impide cargar el esquema, aunque pudiera ser equivalente. Los siete patrones del contrato la cumplen.

**Plazos.** El informe completo tiene dos segundos y cada patrón, uno como máximo; si al informe le queda menos, el patrón recibe solo ese resto. Si se agota cualquiera, la validación se interrumpe y devuelve un único error de categoría `Timeout`: un informe que no se ha comprobado entero **nunca se acepta**. El plazo se consulta desde el propio trabajo, sin hilos aparte, así que no queda nada en marcha. La lectura del JSON no se puede cortar a medias: la limitan los 256 KB y el plazo se consulta al terminar. .NET comprueba los plazos cada cierto trabajo, así que puede haber un exceso pequeño, no un segundo más.

**Errores.** Cada uno lleva categoría, código y lugar, por ejemplo `Contract`, `pattern_mismatch` y `/checks/1/error_code`. Se devuelven 20 como máximo. Nunca incluyen valores del informe, nombres de campos desconocidos ni mensajes internos de .NET: un campo desconocido solo indica el objeto que lo contiene.

| Archivo de `Kerass.Core` | Función |
|---|---|
| `ReportValidator.cs` | Punto de entrada: ejecuta los pasos |
| `ReportLimits.cs` | Los límites y los plazos, en un solo lugar |
| `Deadline.cs` | Plazo total de la validación |
| `ValidationResult.cs` | Resultado y forma de los errores |
| `ContractSchema.cs` | Intérprete del esquema |
| `ReportSemantics.cs` | Fecha y rango de los números |
| `JsonNumber.cs` | Signo y tipo de un número sin redondearlo |

### El Dockerfile, por etapas

1. **build:** compila con el SDK. Recibe de `contracts/` solo el esquema, mediante un contexto adicional definido en `compose.yaml`.
2. **test:** ejecuta las pruebas.
3. **publish:** separa los archivos que necesitan la API y la herramienta de administración.
4. **final** y **admin:** parten de una imagen con solo lo necesario para ejecutar y copian esos archivos. No contiene compilador, código fuente ni pruebas.

### Versiones y dependencias

| Qué se fija | Dónde |
|---|---|
| SDK de .NET, 10.0.405 | `global.json`, y la imagen en el `Dockerfile` |
| Imágenes de Docker | `Dockerfile` y `compose.yaml`, con su huella `sha256` |
| `Npgsql` 10.0.4, el conector de .NET para PostgreSQL | `Kerass.Storage`, con versión exacta |
| Paquetes de las pruebas: `xunit.v3` 4.0.4, `Microsoft.AspNetCore.Mvc.Testing` 10.0.16 y `JsonSchema.Net` 8.0.5 | Los dos proyectos de `server/tests/`, con versión exacta |
| Ejecutor de pruebas | Lo incorpora `xunit.v3`: cada proyecto de pruebas es un programa que se ejecuta directamente |

`global.json` **solo fija el SDK**; no elige el ejecutor de pruebas. Por eso no se usa el comando `dotnet test`, que no se ha probado con esta configuración.

El servicio usa un único paquete externo, `Npgsql`; `Kerass.Core` sigue sin ninguno. Los paquetes que necesitan a su vez los de pruebas no tienen un archivo de bloqueo propio; se podrá añadir si crece su número.

## Seguridad del contenedor

| Medida | Efecto |
|---|---|
| Puerto publicado solo en `127.0.0.1` | No se puede acceder desde otros equipos |
| Usuario sin privilegios | El programa no se ejecuta como administrador |
| Sistema de archivos de solo lectura, salvo `/tmp` | No puede modificarse a sí mismo |
| Sin permisos especiales de Linux ni posibilidad de obtenerlos | Limita el daño si hubiera un fallo |
| 256 MB de memoria, 1 CPU y 100 procesos e hilos como máximo | No puede agotar el equipo |
| Solo la base y la API se reinician solas, y no si se detuvieron a mano | Vuelven tras una avería sin aplicar migraciones |
| Telemetría de las herramientas de .NET desactivada | No envían datos de uso |

La base de datos tiene las mismas medidas y, además, **ningún puerto publicado**: está en una red interna, sin salida a Internet, que solo comparte con la API y `migrate`. Sus registros omiten las filas, las órdenes y los valores que causan un error, porque podrían contener datos de un informe.

Las conexiones usan solo [HTTPS](#https) y toda ruta exige una credencial, salvo el alta, que exige un código, y las de salud.

### Comprobar la configuración

`deploy/Test-KerassDeployment.ps1` revisa `compose.yaml`, solo y junto con `compose.itsm.yaml`. No arranca nada ni abre `deploy/.env`. Falla si algún servicio publica un puerto, salvo la API en `127.0.0.1:5443`; si cambia de red; si pierde los permisos restringidos, la solo lectura o los límites anteriores, o arranca solo, salvo la base y la API, que deben tener exactamente `unless-stopped`; si accede a carpetas o volúmenes no previstos; o si hay una contraseña escrita en el archivo. Un servicio nuevo también hace que falle, hasta que se decidan sus redes.

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy\Test-KerassDeployment.ps1

# Además, comprueba que detecta defectos introducidos en copias temporales
powershell -ExecutionPolicy Bypass -File .\deploy\Test-KerassDeployment.ps1 -SelfTest
```

Comprueba lo escrito en esos dos archivos, no los contenedores que ya existan. Tampoco el usuario sin privilegios de la API, que se fija en el `Dockerfile`. Conviene ejecutarlo tras cambiar cualquiera de los dos archivos.

## Resultados

Los del contrato están en [su guía](CONTRATO.md#pruebas).

### Operación (bloque 10A)

Obtenidos el 25 de diciembre de 2026, solo con contenedores desechables, ya retirados. **No se ha creado ninguna tarea de Windows ni se ha arrancado el KERASS real:** de este solo se ha consultado el estado, que dijo `DETENIDO`.

| Comprobación | Resultado |
|---|---|
| Estado, avisos, arranque, parada e instalador, con `deploy/maintenance-test/Test-KerassOperations.ps1` | 56 correctas de 56 |
| Copias y mantenimiento, con `Test-KerassMaintenance.ps1` | 41 de 41; 8 son nuevas |
| Configuración de los contenedores, con `Test-KerassDeployment.ps1 -SelfTest` | Correcta |
| Todas las pruebas del servidor, que no ha cambiado | 793 de 793 |
| Defectos introducidos en estos scripts | 10 detectados de 10 |

Las dos primeras dan lo mismo en PowerShell 5.1 y 7.6.6 ([detalle](AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b)). La batería del servidor no se repitió entonces, porque su código no cambió.

- **Vuelve sola:** se provocó la caída de la base y volvió, la API la encontró y la migración pendiente siguió sin aplicarse.
- **Simulado:** las tareas ausentes, repetidas o desactivadas y la notificación. La falta de Docker se simuló dirigiendo las órdenes a una dirección sin respuesta.
- **Certificado:** el de otra dirección se probó de verdad; el caducado y el próximo a caducar, solo con fechas inventadas.
- **Sin probar:** la tarea instalada, una notificación real, el cierre de Docker Desktop y el reinicio del equipo.

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy\maintenance-test\Test-KerassOperations.ps1
```

Con `-WithoutDocker` solo hace las comprobaciones que no arrancan contenedores.

### Tarea de mantenimiento (preparación, bloque 10C)

Obtenidos el 26 de diciembre de 2026 en Windows PowerShell 5.1. **No se ha creado ninguna tarea en Windows:** el Programador de tareas es una imitación en memoria. Las órdenes de la tarea sí se ejecutan tal cual, desde una copia de los scripts, con una base, unas contraseñas y una carpeta de copias desechables.

| Comprobación | Resultado |
|---|---|
| Instalar, consultar, ejecutar y retirar, con `deploy/maintenance-test/Test-KerassMaintenanceTask.ps1` | 50 correctas de 50 |
| Operación, con `Test-KerassOperations.ps1` | 56 de 56 |
| Copias y mantenimiento, con `Test-KerassMaintenance.ps1` | 41 de 41 |

- **Tareas cambiadas:** detecta nueve cambios distintos, y si Windows guardara algo distinto de lo pedido, la retira.
- **Errores:** sin Docker, sin KERASS, con la base detenida y con una copia que no se puede restaurar. Los anota, no limpia y la ejecución siguiente termina bien.
- **Repetirla** no hace otra copia, no borra más y no escribe en el registro del mantenimiento.
- **Limpieza:** sin `-Clean`, lo vencido sigue en la base; con `-Clean`, solo se borra eso.
- **Defecto corregido:** si la carpeta de copias quedaba abierta a otras cuentas, el mantenimiento se negaba a usarla sin que nadie lo supiera. Ahora avisa.
- **Sin probar aquí:** lo que hace Windows con la tarea, que se comprobó [después](#instalación-de-la-tarea-de-mantenimiento), si se ve una ventana un instante y estos cambios en PowerShell 7.

```powershell
powershell -ExecutionPolicy Bypass -File .\deploy\maintenance-test\Test-KerassMaintenanceTask.ps1
```

Necesita la imagen `kerass-admin:mantenimiento-prueba`, que crea `Test-KerassMaintenance.ps1`.

### Instalación de la tarea de mantenimiento

Hecha el 26 de diciembre de 2026, con autorización. Está instalada **sin `-Clean`: solo copia**.

| Comprobación | Resultado |
|---|---|
| Permisos de la carpeta del repositorio | Se retiró `Usuarios`. Quedan el usuario, los administradores y el sistema. Las carpetas superiores no cambiaron |
| Tarea guardada por Windows | La prevista, según `-Action Status` y su definición. Bastó una cuenta sin elevar |
| Lanzada a mano desde el Programador | Terminó con 0. No copió, porque la última copia era reciente |
| Copia hecha aparte con el mismo script | 12 tablas y 50 filas, restaurada e idéntica. La base no cambió |
| `Get-KerassStatus.ps1` | `CORRECTO` |

**Comprobado en el Windows real**

| Comprobación | Resultado |
|---|---|
| Ejecución a su hora, a la 01:20 del 26 de diciembre | Terminó con 0 en unos 3 segundos, con sus dos pasos. Ninguna ejecución perdida; la siguiente quedó para las 02:20 |
| Registro de KERASS | Sin líneas nuevas, como debe ser: no tocaba copiar y no había nada que avisar. **Una ejecución así solo deja rastro en Windows** |
| Límite de 2 horas y una sola a la vez | Guardados en la tarea (`PT2H`, `IgnoreNew`). No se ha visto a Windows aplicarlos |
| Última copia, la hecha a mano | Restaurada otra vez en un contenedor desechable: 12 tablas y 50 filas, idénticas |
| Notificaciones | **Desactivadas por el usuario en Windows:** ningún aviso se vería. No hay constancia de ninguno, tampoco en el registro |

El historial del Programador de tareas está desactivado en Windows. Las horas y la duración salen de la propia tarea y del registro «Windows PowerShell». Windows guarda un solo resultado para los dos pasos.

**Comprobado solo en entornos simulados:** si el proceso se corta a mitad de una copia, no queda publicada y las anteriores siguen intactas, que es lo que ocurriría al cumplirse las 2 horas; y con otra operación en marcha, el mantenimiento no hace nada.

**Pendiente**

- **Una copia hecha por la propia tarea.** Toca desde las 20:49:54 del 26 de diciembre, hora local, así que la haría la ejecución de las 21:20, con la sesión iniciada y Docker abierto. Si antes se hace otra copia a mano, se retrasa.
- **Una notificación real.** Además de estar desactivadas, hay un posible defecto: Windows no da ningún estado para PowerShell, quizá porque nunca ha mostrado una, y el script solo avisa si ese estado es «activado». Puede que, incluso activándolas, no apareciera la primera. No se ha corregido, porque no se puede comprobar sin activarlas.

### Activación del KERASS real (bloque 10C, fases 1 a 3)

Hecha el 26 de diciembre de 2026, con autorización, desde el commit `8a891da` y siguiendo el [procedimiento ensayado](#activar-0006-y-volver-atrás). La base solo contiene datos ficticios.

| Comprobación | Resultado |
|---|---|
| Copia previa, en `0005` | 12 tablas y 49 filas, restaurada e idéntica. Guardada también en `%LOCALAPPDATA%\KERASS-backups\antes-10c`, fuera de la rotación |
| Imágenes anteriores | Conservadas con la etiqueta `antes-10c` |
| Recrear la base | Mismo volumen y datos idénticos. Ahora tiene `restart: unless-stopped`, igual que la API |
| Migración `0006` | Aplicada. Solo cambió el registro de migraciones |
| API nueva | `live` y `ready`, 200. No fue necesaria la vuelta atrás |
| HTTPS | Windows acepta el certificado sin omitir comprobaciones. Solo escucha en `127.0.0.1:5443` y rechaza HTTP |
| Ocho consultas de administración | Correctas, sin modificar ninguna tabla |
| `Get-KerassStatus.ps1` | `CORRECTO, con avisos`: falta la tarea de mantenimiento, como se esperaba |
| LEVIAIR | Sin cambios. La API no tiene su configuración ni comparte redes, y el envío sigue en pausa |
| Copia posterior a `0006`, con KERASS en marcha | `kerass-auto-20261225-233149`, en `automaticas`: 81,5 KB, 12 tablas y 50 filas, restaurada en una base y un volumen nuevos e idéntica. La base real no cambió |

Las horas de los nombres de las copias son UTC.

La tarea de mantenimiento se instaló [después](#instalación-de-la-tarea-de-mantenimiento). **Pendiente y sin autorizar:** instalar el agente y el laboratorio (10D). **No hay ningún agente instalado ni informes automáticos.** Tampoco se han probado en el entorno real `-Clean`, la vuelta atrás ni el reinicio automático.

### Activación, limpieza y recuperación (ensayo de 10C)

Obtenidos el 25 de diciembre de 2026 con PowerShell 5.1, y [repetidos en parte en la 7.6.6](#el-ensayo-en-powershell-766), con datos ficticios y contenedores, volúmenes e imágenes propios, sin puertos publicados y ya retirados. **El KERASS real no se usó en este ensayo.** Se activó [después](#activación-del-kerass-real-bloque-10c-fases-1-a-3). No quedan como prueba automática: se hicieron con guiones temporales.

**Activación y vuelta atrás.**

| Comprobación | Resultado |
|---|---|
| Recrear la base y aplicar `0006` sobre datos creados en `0005` | Todas las filas idénticas; solo se añade el registro de la migración. Repetirla no cambia nada |
| `0006` con un error añadido al final | Se revierte entera: datos y estructura intactos |
| API nueva con `0006` | Salud, alta, informes, duplicados, rechazos y revocación, correctos |
| API antigua, la que usaba el KERASS real antes de 10C, con `0006` | Los mismos resultados. Siete consultas de su herramienta también funcionan |
| Copias de `0005` y `0006` restauradas en volúmenes nuevos | Idénticas al original, y la API correspondiente funciona. El volumen original no cambió ni un byte |
| [Procedimiento de recuperación](#restaurar-una-copia-en-un-volumen-nuevo) a `0005`, con nombres desechables | Completo: los dos resúmenes, iguales, y el volumen de origen conservó lo posterior a la copia |

**Limpieza con `-Clean`.** Se escribió antes qué debía pasar con cada fila y se compararon todas, antes y después. Había dos organizaciones y ocho equipos.

| Dato | Antes | Después | Detalle |
|---|---|---|---|
| Informes | 22 | 17 | 5 borrados, 6 vaciados y 11 sin cambios. En los vaciados, el resto de la fila quedó igual |
| Auditoría | 10 | 9 | 3 entradas de más de un año borradas y una `data.cleaned` nueva por organización |
| Incidencias, tickets y sus autorizaciones | 5, 5 y 1 | Iguales | De más de un año y en todos sus estados, salvo «enviándose» |
| Credenciales, códigos de alta, equipos, últimos estados, organizaciones y estado del envío | 3, 4, 8, 7, 2 y 1 | Iguales | Incluidas una credencial revocada y códigos usados, cancelados y caducados |

- **Límites de cada plazo:** correctos una hora antes y una hora después de los 7 días, los 30 días y el año.
- **Último informe:** se conserva con su contenido aunque tenga 90 días, y aunque después llegara otro atrasado. Si no consta cuál es el último, no se toca ninguno.
- **Hora de recepción:** es la que cuenta. Un informe recibido hace 40 días con hora de hoy se borra; uno recibido ayer con hora de hace 60, no.
- **Segunda limpieza:** 0 cambios, y todas las filas idénticas. Tampoco añade auditoría.
- **Después de limpiar:** la credencial sigue valiendo, y el reenvío de un informe ya vaciado se reconoce como duplicado.
- **Sin espacio, con una copia que no se puede restaurar, sin la imagen de la herramienta, con una herramienta antigua o con la base parada:** código 1 y ninguna fila cambiada.
- **Error a mitad de la limpieza:** se provocó en el paso de auditoría. Código 1; lo ya borrado eran solo informes vencidos, estaba en la copia previa y quedó anotado. Al repetirla, terminó lo que faltaba.

**Restauración.** Los resultados de cada caso están en [qué hace `pg_restore`](#qué-hace-pg_restore-en-cada-caso). En todos los rechazos la base quedó intacta. Se probaron 30 copias dañadas. `Test-KerassBackup.ps1` las comprobó todas en PowerShell 7.6.6 y seis de ellas, incluidas las cinco aceptadas por `pg_restore`, en la 5.1:

| Copia | `pg_restore` | `Test-KerassBackup.ps1` |
|---|---|---|
| Cortada en 6 puntos | Rechaza las 6, sin crear nada | Rechaza las 6 |
| Con un byte cambiado en 24 puntos | Rechaza 19, sin crear nada. **Acepta 5** | Rechaza las 24 |

En las cinco aceptadas, los datos y la estructura coincidían: el cambio cayó en una parte del archivo que no los altera. No garantiza que ocurra siempre.

También se comprobaron dos usos **prohibidos**, sobre una base con otros datos. Sin las dos opciones, `pg_restore` siguió tras 116 errores y **mezcló las organizaciones de las dos bases**. Con `--clean --if-exists`, terminó con código 0 y **los datos anteriores desaparecieron sin aviso**.

**Sin probar en el ensayo:** nada de esto con los datos, las contraseñas, el certificado ni el puerto del KERASS real; `Get-KerassStatus.ps1` y `Switch-KerassService.ps1` tras una recuperación; y la limpieza con la API recibiendo informes a la vez.

#### El ensayo en PowerShell 7.6.6

Se usó sin instalarla, con otra base desechable y los mismos casos. **Los resultados coinciden con los de la 5.1:**

| Comprobación | Resultado |
|---|---|
| `-Clean` | 20 informes de 20, como estaba previsto: 5 borrados, 5 vaciados y 10 iguales. Auditoría, incidencias, tickets y credenciales, correctos |
| Segunda limpieza | Todas las filas idénticas |
| Sin espacio, copia que no se puede restaurar y base parada | Código 1, sin limpiar |
| Error a mitad de la limpieza | Solo se borró lo vencido, y la siguiente terminó |
| Copias dañadas, con `Test-KerassBackup.ps1` | 30 rechazadas de 30, y otra cortada con la huella rehecha. La buena, aceptada |
| `pg_restore` sobre una base vacía | Idéntica al original |
| `pg_restore` sobre una base ocupada o con la estructura de `0001` | Rechazado, y las bases quedaron intactas |
| Comparación de los dos resúmenes | Distingue copias iguales y distintas |

No se repitieron en la 7.6.6 la activación, el recorrido completo de recuperación a `0005` ni la API después de limpiar.

### Limpieza, copias y capacidad (entrega 8)

Obtenidos el 25 de diciembre de 2026, solo con datos ficticios y bases desechables, ya retiradas. **La base real no se usó en estas pruebas.** `0006` y las copias llegaron a ella en el [bloque 10C](#activación-del-kerass-real-bloque-10c-fases-1-a-3).

| Comprobación | Resultado |
|---|---|
| Todas las pruebas | 793 correctas de 793, sin omisiones: 294 unitarias y 499 de integración. Estas últimas, cinco veces seguidas |
| Pruebas nuevas, incluidas en las anteriores | 23 |
| Defectos introducidos en la limpieza | 13 detectados de 14 |
| Copias y mantenimiento, con `deploy/maintenance-test/Test-KerassMaintenance.ps1` | 33 comprobaciones correctas de 33 |
| Defectos introducidos en los scripts de copia | 16 detectados de 16 |

El defecto no detectado quitaba la organización de la regla de borrado. No cambia nada: la misma regla consulta el último estado, que ya está aislado por organización. Es una protección repetida.

**Copias.** Se rechazan una cortada, una con un solo byte cambiado, una cortada con la huella rehecha y dos que se restauran bien, pero con otros datos u otros permisos. Sin espacio, con la base parada, con otra copia en marcha o si la copia no se puede restaurar, no se limpia nada. Tampoco arranca la base ni toca los archivos ajenos.

**Límite de las pruebas corregido.** La base de pruebas admitía 30 conexiones y la batería, con las pruebas nuevas, las agotaba (error `53300`): fallaban una o dos pruebas distintas cada vez. Ahora admite 60. La base real sigue en 30. En otra ronda anterior falló también una prueba de configuración de tickets cuyo mensaje no se guardó; no ha vuelto a fallar.

#### Capacidad

`deploy/Measure-KerassCapacity.ps1` crea 50 equipos con siete días de informes, uno cada 5 minutos: 100.800 con contenido. Van de hace 8 días a hace 1, para que haya un día por vaciar. Añade 14.400 ya vaciados y de más de 30 días, para que haya un día por borrar. Es el trabajo de una limpieza diaria. La base tiene los mismos límites que la real: 256 MB de memoria y 1 CPU.

| Medida | Antes de limpiar | Después |
|---|---|---|
| Tamaño de la base | 186 MB | 186 MB; 189 MB tras recibir otro día de informes |
| Informes, sin índices | 158 MB | 158 MB; 159 MB tras otro día |
| Índices de informes | 19,5 MB | 19,5 MB; 20,7 MB tras otro día |
| Registro de transacciones, aparte | 128 MB | 128 MB |
| Recibir un informe por la API, mediana de 50 | 13 ms | 15 ms |
| `device status`, con el arranque de la herramienta | 1,2 s | 1,2 s |
| `report list`, con el arranque | 1,3 s | 1,6 s |

| Operación | Resultado |
|---|---|
| Limpiar un día: 14.400 vaciados y 14.400 borrados | 2,6 s |
| Repetirla sin nada que borrar | 1,5 s, casi todo arranque |
| Copiar, restaurar y comparar | 28,8 s |
| Tamaño de la copia | 13,9 MB |
| Memoria propia y compartida de PostgreSQL | Entre 66 y 75 MB. Con la caché de disco llega a los 256 MB; ninguna muerte por falta de memoria |

Son las cifras de la última de tres mediciones. En las otras dos, la limpieza tardó 3,0 y 3,1 s y la copia, 31,8 y 32,5 s.

**Disco lleno**, con otra base pequeña que vive en memoria:

| Situación | Resultado |
|---|---|
| Disco lleno | De 40 envíos, 2 guardados y 38 respondidos con 503. PostgreSQL sigue en marcha |
| Tras liberar espacio | Responde en 0,6 s, sin reiniciar nada |
| Reenviar todos, con los mismos bytes | 50 enviados y 50 guardados, sin pérdidas ni duplicados |
| Llenarlo otra vez y escribir directamente en PostgreSQL | Las órdenes fallan y sigue en marcha |

**Qué no demuestra**

- Los informes de siete días se insertaron en la base directamente. No es una prueba de 50 equipos enviando a la vez.
- El contenido sale de los tres ejemplos, de unos 1.800 bytes. Los de un equipo real pueden ocupar más, y los ejemplos se comprimen muy bien: la copia real será mayor en proporción.
- No se ha medido un mes entero, con sus 331.000 filas ya vaciadas, ni una limpieza muy atrasada.
- No se ha llenado un disco real. PostgreSQL puede detenerse si no cabe su registro de transacciones; aquí no ha ocurrido, pero no se descarta.
- Las cifras son de este equipo.

El script no empieza si C: no puede conservar 90 GB libres, y se detiene si baja de ellos. Llegó a negarse de verdad entre dos mediciones, porque el disco virtual de Docker crece y no se reduce solo.

### Controles de seguridad (entrega 7)

Obtenidos el 25 de diciembre de 2026, solo con datos ficticios y bases desechables, ya retiradas. La base real no se ha usado.

| Comprobación | Resultado |
|---|---|
| Todas las pruebas, tres veces seguidas | 770 correctas de 770 cada vez, sin omisiones: 294 unitarias y 476 de integración |
| Pruebas nuevas, incluidas en las anteriores | 8 |
| Las de caída de la base y TLS, repetidas cinco veces más | Correctas todas las veces |
| Defectos introducidos a propósito en copias del servicio | 5 detectados de 5 |
| Configuración de los contenedores | Correcta, con y sin `compose.itsm.yaml` |
| Defectos introducidos en copias de esa configuración | 22 detectados de 22 |

**Defecto encontrado y corregido.** Con los plazos reales y 60 envíos bloqueados a propósito, 27 recibieron 500 en vez de 503: PostgreSQL había cancelado la orden (error `57014`) antes que la API, y esta no lo reconocía como un fallo pasajero. No se perdían informes, porque el agente también los conserva tras un 500. Con la corrección, los 60 recibieron 503, y el informe se guarda una sola vez cuando se libera la ficha.

**TLS**

| Versión | Resultado |
|---|---|
| 1.0 y 1.1 | Rechazadas con el aviso «versión no admitida» |
| 1.2 y 1.3 | Aceptadas |

El saludo de TLS 1.0 y 1.1 se envía escrito a mano, porque un cliente actual puede negarse a usarlos. Un servidor de prueba que sí los admite lo aceptó, así que es válido. Hay dos barreras: la API solo configura 1.2 y 1.3, y la imagen de .NET rechaza las otras aunque la API las permitiera. Cada una tiene su prueba.

**Fallos aislados de las pruebas.** Antes de las tres rondas correctas hubo tres rondas con fallos distintos, que no volvieron a aparecer:

| Fallo | Causa |
|---|---|
| Dos pruebas de 20 envíos simultáneos, con el código **anterior** a esta entrega | Comprobada: coincidieron y agotaron las 30 conexiones de la base de pruebas |
| Una transacción quedó 10 segundos sin actividad y PostgreSQL cerró su conexión | Sin confirmar. Probablemente, esperas dentro del proceso de pruebas con el equipo ocupado |
| Una prueba de caída recibió el 503 antes del momento previsto | Sin confirmar. Había dos compilaciones a la vez y el plazo para conectar es de 2 segundos |

### Fallos y límites (entrega 6)

Obtenidos el 25 de diciembre de 2026, solo con datos ficticios y bases desechables, ya retiradas. La base real no se ha usado. No hizo falta cambiar el servicio. Las pruebas usaban un plazo de 2 segundos en la API, y por eso no vieron el defecto que se corrigió en la [entrega 7](#controles-de-seguridad-entrega-7).

| Comprobación | Resultado |
|---|---|
| Todas las pruebas | 762 correctas de 762, sin omisiones: 294 unitarias y 468 de integración |
| Pruebas nuevas, incluidas en las anteriores | 48: 7 de caída de la base y 41 de la descripción OpenAPI |
| Las de caída, repetidas cinco veces más | Correctas todas las veces |
| Defectos introducidos a propósito en copias | 15 detectados de 15: 9 en el servicio y 6 en `openapi.json` |

En las pruebas de caída, la API se conecta a PostgreSQL a través de un intermediario que corta, congela o pierde respuestas cuando se le pide.

Además, una comprobación manual con la imagen definitiva, por HTTPS, y un PostgreSQL desechable que se detuvo y se congeló de verdad:

| Situación | Informes y altas | `ready` y `live` | Al volver |
|---|---|---|---|
| Base detenida | 503 | 503 y 200 | Guardados al primer intento |
| Base congelada | 503 en 7 segundos; solo se probó un informe | 503 y 200 | Guardado al primer intento |
| Base cortada de golpe mientras llegaban 14 informes | 12 guardados y 2 con 503 | No se consultó | Al reenviar los 14: 2 guardados y 12 duplicados |

Al terminar había 18 informes de los 18 enviados, ninguno repetido, y la API no se había reiniciado. Sus registros no contenían secretos. Hubo dos rondas anteriores que no se cuentan, por errores del script de prueba.

### Consulta de informes (entrega 5)

Obtenidos el 25 de diciembre de 2026, solo con datos ficticios y una base desechable, ya retirada. Después se comprobó [en la base real](#en-la-base-real).

| Comprobación | Resultado |
|---|---|
| Todas las pruebas, con la imagen definitiva | 714 correctas de 714, sin omisiones: 294 unitarias y 420 de integración |
| Pruebas nuevas | 21, incluidas en las anteriores |
| Defectos introducidos a propósito en una copia | 13 detectados de 13. Entre ellos: tomar como estado el último recibido, contar incidencias resueltas o de otro equipo, no señalar el reloj equivocado y escribir en la auditoría |
| Las dos órdenes desde PowerShell 5.1 | Tablas y tildes correctas |

#### En la base real

El mismo día, con autorización y solo para leer, en la organización ficticia `Pruebas`. Se recompiló la herramienta y se arrancó únicamente la base de datos: ni la API, ni el proxy, ni las migraciones.

| Equipo | Último estado | Informes | Incidencias abiertas |
|---|---|---|---|
| `Puesto ficticio 1` | crítico | 3 | 1, la de la [prueba con LEVIAIR](INTEGRACION-LEVIAIR.md) |
| `Puesto ficticio 2` | correcto | 1 | 0 |

| Comprobación | Resultado |
|---|---|
| `report list` | Muestra los cuatro informes ficticios guardados, todos con la hora fiable. En cada equipo, el actual es el más reciente |
| Contraste con los datos leídos directamente de PostgreSQL | Coinciden estados, horas, incidencias e identificadores |
| Las 12 tablas, antes y después | Idénticas en número de filas y en contenido |
| Al terminar | Base detenida sin errores. LEVIAIR no se utilizó y siguió en marcha, sin cambios |

No ha habido ocasión de ver allí un informe atrasado ni un reloj equivocado: eso solo se ha probado en la base desechable.

### Incidencias y tickets (bloque 3B.1)

Obtenidos el 24 de diciembre de 2026, solo con datos ficticios, bases desechables y el simulador. En aquel momento no se aplicó al entorno del usuario ni se conectó al LEVIAIR real; eso llegó en [3B.3](INTEGRACION-LEVIAIR.md#en-los-entornos-reales).

| Comprobación | Resultado |
|---|---|
| Todas las pruebas, con la imagen definitiva | 667 correctas de 667, sin omisiones: 294 unitarias y 373 de integración |
| Defectos introducidos a propósito | 32 detectados de 32: 28 en copias del código y 4 en la estructura de una base desechable. Dos se detectaron tras mejorar las pruebas |
| Actualización desde `0002` con datos ficticios | Los datos anteriores siguen iguales; repetirla no cambia nada |

Recorrido manual por HTTPS, con la imagen definitiva y el simulador en otro proceso:

| Paso | Resultado |
|---|---|
| Un informe con dos problemas críticos, enviado tres veces | Dos tickets, a los 6 segundos |
| Matar la API con un ticket creado y sin respuesta | Al volver esperó a que caducara la reserva, encontró el ticket y lo anotó: 3 minutos y 3 segundos en total |
| Otro informe mientras ese envío estaba detenido | Guardado |
| Congelar la base 12 segundos | `ready` 503; después, 200 sin reiniciar la API |
| Al terminar | **6 encargos, 6 tickets y 0 duplicados**, con las mismas referencias en los dos lados |
| Secretos, referencias o identificadores en los registros | Ninguno |
| Memoria | API, 34 MiB; PostgreSQL, 74 MiB con sus datos en memoria |

Un primer intento del recorrido no llegó a conectar con la API, porque el cliente de prueba no tenía permiso para leer el certificado. Se corrigió el script, no el servicio, y se repitió entero.

La RAM libre del equipo no bajó de 5,6 GiB en la validación. Al compilar, con más programas abiertos, había llegado a 1,3.

### Alta y recepción guardada (bloque 4C)

Obtenidos el 24 de diciembre de 2026, solo con datos ficticios y bases desechables. Aplicado al entorno del usuario más tarde, en la entrega 2 de 3B.3. Aprobado. No añade ninguna migración.

| Comprobación | Resultado |
|---|---|
| Todas las pruebas | 527 correctas de 527: 238 unitarias y 289 de integración |
| Defectos introducidos a propósito en una copia | 9 detectados de 9: credencial en caché, sin comparar la instalación, sin límite de envíos a la vez, cupo común en vez de por equipo, credencial en los registros y otros cuatro |
| Imagen definitiva, por HTTPS | 9 altas correctas; repetir un código da 401; un cliente que no confía en el certificado no conecta |
| 540 informes con 8 envíos a la vez | 366 guardados y 174 rechazados con 429, por pasar de 4 envíos a la vez de un mismo equipo; 0,9 segundos |
| Tiempo de respuesta en esa prueba | Mediana de 9 ms; el 95 %, en menos de 42 ms |
| Memoria de la API | 18 MiB en reposo y 41 MiB después |
| Memoria de PostgreSQL | 74 MiB antes y 94 MiB después, con sus datos en memoria |
| Secretos o identificadores en los registros de la API y de PostgreSQL | Ninguno |

### Entorno del usuario (bloque 4B.4)

Obtenidos el 24 de diciembre de 2026.

| Comprobación | Resultado |
|---|---|
| Copia de seguridad previa | Restaurada en una base desechable: estructura, permisos y datos idénticos |
| Ensayo de `0002` sobre la copia restaurada | Correcto |
| Destino de la migración | Confirmado desde el propio contenedor de migraciones antes de aplicarla |
| Migración `0002` | Aplicada; estructura y permisos idénticos al ensayo y datos anteriores iguales. Repetirla no cambia nada |
| `live` y `ready` por HTTPS, después | 200 |
| Permisos de `deploy/.env` | Solo el usuario, administradores y sistema; contenido sin cambios |
| Las siete órdenes, en la organización `Pruebas` | Correctas. El código se emitió en una terminal desconectada, sin que nadie lo viera, y después se anuló |
| Modificar, borrar o vaciar la auditoría | Rechazado a la administración y a la propietaria |

### Herramienta de administración (bloques 4B.2 y 4B.3)

Obtenidos el 24 de diciembre de 2026, siempre en bases desechables.

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 498 de 498, sin omisiones: las 464 anteriores y 34 nuevas |
| Veinte emisiones simultáneas para un equipo | Solo sirve un código |
| Treinta altas cruzadas con una revocación | Nunca queda acceso, sin bloqueos mutuos |
| Fallo al anotar la auditoría | No se hace la operación |
| Registros de la base de pruebas | Sin códigos, contraseñas ni valores de las filas |

Se repiten con el comando de pruebas, salvo la última. También fueron manuales, con el contenedor real y la base de pruebas:

| Comprobación | Resultado |
|---|---|
| Todas las órdenes | Correctas; cerca de 1 segundo cada una |
| `device enroll` sin terminal y con ella | Se niega en el primer caso; muestra el código en el segundo |
| `docker logs` después de mostrar un código | Docker no puede leer nada |
| Memoria máxima, en una consulta | 16 MiB de 128 |
| Defectos introducidos a propósito en copias del código | 3 de 3 detectados |

Ver el código en una ventana de PowerShell manejada por una persona sigue sin probarse.

### Base de datos de identidad (bloque 4B.1)

Obtenidos el 24 de diciembre de 2026, siempre en bases desechables.

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 464 de 464, sin omisiones: las 403 anteriores, tres de ellas adaptadas, y 61 nuevas |
| Actualización desde `0001` con datos ficticios | Los datos siguen iguales; repetirla no cambia nada |
| Veinte altas simultáneas con un código | Una credencial y 19 rechazos |
| Alta y revocación a la vez, en ambos órdenes | No queda ningún acceso abierto |
| Fallo al crear la credencial o al anotar la auditoría | No se gasta el código ni cambia la credencial anterior |
| Modificar o borrar la auditoría | Rechazado, también a la propietaria |
| Registros de la base de pruebas | Sin contraseñas ni valores de las filas |

Se repiten con el comando de pruebas, salvo la última. También fueron manuales:

| Comprobación | Resultado |
|---|---|
| Instalación desde cero | Correcta |
| Error al final de `0002` | La base queda como estaba, solo con `0001` |
| Defectos introducidos a propósito en copias de `0002` | 7 de 7 detectados; el séptimo, quitar el bloqueo de la ficha, tras mejorar una prueba |
| Volúmenes sin nombre tras las pruebas | Ninguno nuevo |

### HTTPS (bloque 4A)

Obtenidos el 24 de diciembre de 2026.

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas | 403 de 403, sin omisiones: las 396 anteriores y 7 nuevas |
| `curl.exe` y PowerShell 5.1, sin confiar en el certificado | Rechazan la conexión |
| `curl.exe` confiando en él solo para esa orden (`--cacert`) | 200, con la verificación activa |
| Script de confianza: requisitos, huellas y retirada selectiva, en un almacén en memoria | 27 de 27 |
| Instalación en `CurrentUser\Root` | Se añadió un solo certificado, el indicado. `LocalMachine` no cambió |
| PowerShell 5.1 y `curl.exe`, después de instalarlo | 200, sin ignorar errores |
| Chrome, después de instalarlo | `Healthy`, sin advertencias. Prueba hecha por el usuario |
| HTTP en el 5080, después de retirarlo | Conexión rechazada: nadie escucha |
| HTTP enviado al 5443 | Sin respuesta |
| Acceso por las demás direcciones del equipo | No conecta |
| Clave privada | Solo en el volumen; no está en las imágenes, los registros ni el repositorio |
| Recrear el contenedor | Conserva el certificado |
| Entorno completo desde parado, con `up -d --build` | Certificado conservado, migración «ya aplicada», y `live` y `ready` con 200 por HTTPS |

Tras retirar HTTP se repitieron las 403 pruebas y las de PowerShell 5.1, `curl.exe` y Chrome. La retirada del certificado en el almacén real no se ha probado. Con la base de datos apagada, `ready` respondió 503, como corresponde. PowerShell 7 no se ha probado porque no está instalado en este equipo.

### Base de datos (entrega 3)

> Completada y aprobada el 24 de diciembre de 2026. Lo que queda pendiente está en [Limitaciones](#limitaciones).

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 396 de 396, sin omisiones: las 354 anteriores y 42 nuevas |
| Acceso a otra organización o a otro equipo, con consultas sin filtro | No se ve ni se escribe nada ajeno |
| Reutilizar la misma conexión, también tras un error | No recuerda al equipo anterior |
| Operaciones prohibidas a la cuenta de la API | 19 de 19 rechazadas |
| Veinte guardados simultáneos | Un solo informe; los otros 19, reenvío o conflicto según su contenido |
| Guardado cancelado a mitad | No deja nada y se puede repetir |
| Registros de la base de pruebas | Sin contenido de informes ni contraseñas |

Se repiten con el comando de pruebas, salvo la última. Las siguientes también fueron comprobaciones manuales:

| Comprobación | Resultado |
|---|---|
| Creación desde cero | Un comando y 4,5 segundos, con las imágenes ya creadas |
| Sin `deploy/.env` | La base no arranca, con un mensaje claro |
| Datos tras recrear el contenedor y tras cortarlo de golpe | Se conservan |
| Aplicar otra vez las migraciones | No cambia nada |
| Base detenida | `ready` 503 y `live` 200; al volver la base, `ready` 200 sin reiniciar la API |
| Acceso | Sin puerto en Windows; la base no puede salir a Internet |

| Recurso | Medición |
|---|---|
| PostgreSQL en reposo | 20 MiB de memoria de 256 |
| API en reposo | 27 MiB de 256 |
| PostgreSQL durante las pruebas | Unos 100 MiB, con los datos en memoria |
| Base recién creada en disco | 63 MB |
| RAM libre mínima del equipo | 1,48 GiB, con LEVIAIR y otras aplicaciones abiertas. La vigilancia detuvo dos intentos por bajar de 1,5; la ejecución definitiva no bajó de 2,58 |

### Informe real (bloque 2E)

> Completado el 24 de diciembre de 2026. Fue una prueba única (D-41): **no se deben enviar más informes reales** hasta terminar la entrega 7 y autorizarlos expresamente.

Un informe generado en ese momento por el agente, sin modificarlo, en Windows 10 con PowerShell 5.1. Se inspeccionó antes de enviarlo a mano a `127.0.0.1`.

| Comprobación | Resultado |
|---|---|
| Inspección previa: datos del equipo, formas sospechosas y contenido no previsto | Nada encontrado |
| Respuesta | 200, `{"status":"valid","stored":false}` |
| Informes recibidos | 1; el registro lo indica válido y el tamaño coincide |
| Identificadores del informe en los registros | 0 |
| Archivos creados en el contenedor | 0 |
| Limpieza | Informe, identidad temporal, script, contenedor y red retirados; ningún volcado de memoria nuevo |

Demuestra que **ese** informe cumple el contrato, no todos los posibles. Borrar un archivo tampoco destruye físicamente sus datos en el disco.

### Casos hostiles (bloque 2D)

> Completado y aprobado el 24 de diciembre de 2026.

Obtenidos el 24 de diciembre de 2026.

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 354 de 354, sin omisiones: las 299 anteriores y 55 nuevas |
| Contenidos hostiles | 20 tipos, con el error previsto en todos |
| Informe cortado en cada punto posible | Siempre 400 |
| Informes dañados al azar, con semilla fija | 2.000, con la respuesta que decide `Kerass.Core` |
| Peticiones y conexiones anómalas, con Kestrel real | Rechazadas; después, un informe válido sigue dando 200 |
| Plazos reales | 408 a los 30 segundos; conexión sin cabeceras, cerrada a los 10 |
| Privacidad | La marca ficticia no aparece en ninguna respuesta ni registro, tampoco en los de Kestrel |

Los casos anteriores se repiten con el comando de pruebas, que ahora tarda cerca de un minuto. Las siguientes son comprobaciones manuales con el contenedor real:

| Comprobación | Resultado |
|---|---|
| 60 informes de 256 KiB a la vez | Todos atendidos, en 1,5 segundos como máximo |
| Pico del contenedor en esa prueba | 58 MiB de memoria de 256 y 26 procesos e hilos de 100; llegó a usar toda su CPU durante unos instantes |
| Apagado con un envío a medias | 5,5 segundos y código 0. En reposo, 0,5 segundos |
| Acceso por las demás direcciones de este equipo | No se puede conectar |
| Acceso desde un móvil de la misma red | No se puede acceder. Prueba hecha por el usuario |
| Acceso desde otro contenedor de este equipo | **Posible**, a través de Docker Desktop, si se presenta con un `Host` admitido. Con el suyo recibe 400 |

El último resultado confirma lo que ya aceptaba D-39: sin autenticación, cualquier programa de este equipo puede usar la ruta, también desde un contenedor. Se resolverá con la credencial por agente, en la entrega 4.

#### Prueba manual desde un móvil

**Hecha el 24 de diciembre de 2026: el móvil no pudo acceder, como se esperaba.** Los pasos se conservan para repetirla si cambia la configuración de red. Comprueba que otro dispositivo de la misma red no puede entrar. No hay que abrir puertos ni cambiar el cortafuegos.

1. Arrancar el servicio: `docker compose -f deploy/compose.yaml up -d --build api`.
2. En este equipo, abrir `https://localhost:5443/health/live`. Debe mostrar `Healthy`.
3. Averiguar la dirección IPv4 de este equipo con `ipconfig`, en el adaptador conectado al router.
4. Conectar el móvil a esa misma red por wifi, con los datos móviles y la VPN desactivados.
5. En el navegador del móvil, abrir `https://DIRECCIÓN:5443/health/live`. **Lo correcto es que no cargue.** Si aparece un aviso de certificado, `Healthy` u otra respuesta del servicio, el puerto está expuesto. La prueba de esa fecha se hizo con el puerto HTTP que había entonces; con el 5443 no se ha repetido.
6. Detener el servicio: `docker compose -f deploy/compose.yaml --profile test down`.

Que no cargue no indica si lo impide Docker, el cortafuegos o el propio router. No hay que anotar la dirección en el repositorio.

### Recepción HTTP (bloque 2C)

Obtenidos el 24 de diciembre de 2026.

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 299 de 299, sin omisiones: las 241 anteriores y 58 nuevas |
| Ejemplos por HTTP | Los 3 válidos, 200; los 20 inválidos, 422 con su error |
| Tamaño, con Kestrel real | Con y sin `Content-Length`: admite lo permitido y responde 413 por encima |
| Recepción lenta y cliente que se va, con Kestrel real | 408 en el primer caso; en el segundo, ni 408 ni trabajo pendiente. El plazo se acorta a medio segundo en la prueba |
| Privacidad | Una marca ficticia no aparece en respuestas ni en registros |
| Categoría de error nueva, añadida en una copia | Detectada: falla la prueba de traducción |
| Arranque con un esquema dañado, en una copia | El servicio no arranca |
| Puerto | Solo escucha en `127.0.0.1`; la conexión por las demás direcciones del equipo se rechaza |
| Persistencia | Ningún archivo creado en el contenedor, que no tiene volúmenes |

Las cuatro últimas fueron comprobaciones manuales; el resto se repite con el comando de pruebas.

### Kerass.Core (bloque 2B)

Obtenidos el 24 de diciembre de 2026, antes de conectarlo a la API.

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas | 241 de 241, sin omisiones: 206 de `Kerass.Core`, 32 del esquema y 3 de la API |
| Comparación con `JsonSchema.Net`, que actúa de árbitro | 30.446 comparaciones con 29.352 informes distintos, sin discrepancias ([qué significan](#qué-comparan-las-pruebas-diferenciales)) |
| Informes dañados al azar | 20.000, sin ninguna excepción |
| Defectos introducidos a propósito en copias | Primera versión: 24 de 24 detectados, tras añadir una prueba y retirar una comprobación redundante. Correcciones finales: 4 de 5 detectados; para el quinto, quitar la última consulta del plazo, se añadió una prueba, pero no se ha repetido el defecto |
| Imagen de la API | Compila y no contiene `Kerass.Core`, el esquema ni bibliotecas de validación |

Los defectos y la revisión de la imagen fueron comprobaciones manuales; el resto se repite con el comando de pruebas.

#### Qué comparan las pruebas diferenciales

Parten de los 23 ejemplos y cambian **una sola cosa** cada vez: quitan un dato, añaden un campo o sustituyen un valor por otro de una lista fija de 30. No son informes reales ni casos al azar.

| Dato | Cantidad |
|---|---|
| Comparaciones | 30.446 |
| Informes distintos | 29.352; el resto repite alguno, por ejemplo al sustituir un valor por el que ya tenía |
| Aceptados por el esquema, según el árbitro | 935 comparaciones |
| Rechazados por el esquema, según el árbitro | 29.511 comparaciones |

En cada una se comprueba:

- **El intérprete** coincide con el árbitro en si el informe es válido. No se comparan los códigos ni los lugares de los errores, que tienen sus propias pruebas.
- **El validador completo** nunca acepta lo que el esquema rechaza. Y si rechaza algo que el esquema acepta, debe ser por un motivo previsto, con su código y lugar exactos. Ocurre en 61 comparaciones, por una fecha imposible o un número fuera de rango.

El árbitro y el intérprete usan el mismo motor de expresiones regulares, el de .NET, así que esta comparación no detectaría una diferencia con JavaScript. De eso se ocupa la gramática limitada.

Los límites, los plazos, la privacidad y la lectura del JSON se prueban aparte: el esquema no los define.

### Esqueleto (entrega 1)

Obtenidos el 24 de diciembre de 2026 en el equipo de desarrollo, con Windows 10 Pro 22H2 y Docker Engine 29.10.2.

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 3 de 3 correctas |
| Errores introducidos a propósito en copias temporales | 3 de 3 detectados: cambiar la ruta, admitir `POST` y responder bien a cualquier dirección |
| Peticiones reales desde Windows | 200, 404 y 405, como se esperaba |
| Acceso | El puerto solo escucha en `127.0.0.1` |
| Usuario y permisos | Usuario 1654, sin permisos especiales |
| Escritura en la carpeta del programa y en `/etc` | Rechazada; `/tmp` sí admite escritura |
| Imagen final | Sin SDK ni código fuente |
| Cierre | Ordenado, en menos de un segundo y con código 0 |

| Recurso | Medición |
|---|---|
| Memoria de la API en reposo | 21,5 MB |
| Tras 300 peticiones seguidas | 24,8 MB |
| Máximo del contenedor en esa prueba | 32 MB |
| RAM libre mínima del equipo al compilar y probar | 4,2 GB, con LEVIAIR encendido |
| Espacio ocupado en el disco C: | Unos 0,4 GB, algo más de los 0,3 previstos |

## Limitaciones

- Las 300 peticiones, una tras otra, sirven para medir memoria. **No son una prueba de carga.**
- El acceso desde otro dispositivo solo se ha probado con un [móvil](#prueba-manual-desde-un-móvil), en una red. No indica qué lo impide.
- No se ha medido por separado la memoria de la compilación, solo la RAM libre del equipo.
- Solo se ha probado en este equipo.
- `Kerass.Core` solo ha validado un informe real, de Windows 10 con PowerShell 5.1. No se ha probado con los de PowerShell 7 ni Windows 11.
- El cupo común y las conexiones los puede agotar un solo programa de este equipo, aunque no tenga credencial. Cada equipo identificado tiene además su propio cupo.
- Los cupos están en memoria: reiniciar la API los pone a cero.
- Un `report_id` en conflicto y los intentos de alta fallidos quedan en los registros técnicos, sin decir de qué equipo son, y no en la auditoría.
- La [consulta de informes](#consultar-el-estado-y-los-informes) no muestra el contenido de los informes ni avisa de los equipos que han dejado de enviarlos.
- **Con el LEVIAIR real solo se ha creado un ticket ficticio.** Los fallos se han probado con un simulador y con una [copia de su código](PRUEBA-LEVIAIR.md#limitaciones). Ver las [limitaciones de la conexión](INTEGRACION-LEVIAIR.md#limitaciones).
- Si LEVIAIR terminase de crear un ticket más de 2 minutos después de cortarse la conexión, podría haber un duplicado. KERASS lo señala si encuentra varios con la misma referencia, pero no los borra.
- Una incidencia no se cierra sola si el equipo deja de enviar informes, si desaparece el disco o si la regla no se reconoce. Se puede cerrar a mano.
- La integración atiende a una sola organización.
- Las incidencias, los encargos y los códigos de alta usados no se borran: falta decidir su conservación o implementarla.
- Una validación en curso no se interrumpe si el cliente se va: termina en 2 segundos como máximo.
- Los 60 informes simultáneos miden el pico de memoria; tampoco son una prueba de carga.
- La API no tiene comprobación de salud automática de Docker (`healthcheck`); la base de datos, sí.
- **Solo informes ficticios:** el agente ya puede [enviarlos](AGENTE-POWERSHELL.md#envío-de-informes), pero únicamente a mano. Se ha probado con una base desechable y, en PowerShell 5.1, [contra la base real](AGENTE-POWERSHELL.md#validación-contra-el-kerass-real) con un único informe ficticio.
- El certificado caduca el 24 de diciembre de 2027. El [estado](#ver-el-estado) avisa 30 días antes, pero solo si alguien lo consulta o se instala la tarea. No se ha probado cómo responde el agente a uno caducado: exigiría instalar otro en Windows.
- Si PostgreSQL cierra una transacción por llevar 10 segundos sin actividad (error `25P03`), la API respondería 500, según su código. Exigiría que la propia API se detuviera ese tiempo a mitad de un guardado. El agente conservaría el informe.
- RLS no protege si un atacante controla la API por completo ([explicación](#aislamiento-entre-organizaciones-y-equipos)).
- La [limpieza y las copias](#copias-de-seguridad) hay que pedirlas a mano: la tarea está preparada, pero no instalada. Ni la base ni las copias llevan cifrado propio, y las copias están en el mismo disco.
- Sin la tarea instalada, nada avisa si las copias dejan de hacerse o fallan: hay que consultar el [estado](#ver-el-estado).
- La tarea solo funciona con la sesión del usuario iniciada y Docker Desktop abierto.
- La [medición de capacidad](#capacidad) usa informes de ejemplo y no cubre un mes entero.
- La conexión entre la API y la base no va cifrada: no sale de la red interna de Docker.
- Con muchas aplicaciones abiertas, compilar puede dejar este equipo con menos de 1,5 GiB libres.
