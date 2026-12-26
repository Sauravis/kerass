# Estado del trabajo

> Resumen para retomar KERASS. Escrito el 24 de diciembre de 2026 y actualizado el 26, tras activar el servidor real en el bloque 10C (fases 1 a 3). Describe ese momento: antes de seguir, conviene comprobar que nada ha cambiado.

## En resumen

- **Bloque 3B.1** (incidencias y envío de tickets): implementado y **validado con el simulador, aprobado y cerrado**.
- **Bloque 3B.2** (prueba con una copia aislada de LEVIAIR): **completado, probado y aprobado**. [Guía y resultados](PRUEBA-LEVIAIR.md).
- **Bloque 3B.3** (conexión con el LEVIAIR real): **completado, probado y aprobado**, con sus cinco entregas. [Guía y resultados](INTEGRACION-LEVIAIR.md).
- **Bloque 4D** (alta desde el agente): **implementado, validado en PowerShell 5.1 y 7.6.6 y cerrado**. [Guía y resultados](AGENTE-POWERSHELL.md#alta-en-el-servicio-central).
- **Entrega 9** (envío de informes desde el agente): **completada y validada con informes ficticios** en PowerShell 5.1 y 7.6.6, contra la API real con una base desechable. [Guía](AGENTE-POWERSHELL.md#envío-de-informes) y [resultados](AGENTE-POWERSHELL.md#pruebas-del-envío-entrega-9).
- **Envío al servicio KERASS real:** [validado de extremo a extremo](AGENTE-POWERSHELL.md#validación-contra-el-kerass-real) en PowerShell 5.1, con un equipo y un informe ficticios. Desde PowerShell 7 está pendiente y necesita autorización.
- **Entrega 5** (consulta del estado y de los informes con la herramienta): **completada**. Probada en una base desechable, con 714 pruebas correctas de 714. [Guía](SERVIDOR.md#consultar-el-estado-y-los-informes) y [resultados](SERVIDOR.md#consulta-de-informes-entrega-5). [Comprobada en la base real](#entrega-5), con datos ficticios.
- **Entrega 6** (fallos y límites): **completada**, con pruebas de caída de PostgreSQL y la [descripción de la API](CONTRATO.md#descripción-de-la-api). No cambió el servicio. [Resultados](#entrega-6).
- **Entrega 7** (controles de seguridad exigidos antes de recibir informes reales): **completada**. Corrigió un defecto de la API; la corrección está en el KERASS real desde 10C. No autoriza informes reales. [Resultados y límites](#entrega-7).
- **Entrega 8** (limpieza, copias y capacidad): **completada en bases desechables**. `0006` está aplicada al KERASS real desde 10C; la limpieza no se ha usado en él. [Resultados y límites](#entrega-8).
- **Bloques 10A y 10B** (operación del servidor y agente desatendido): **implementados y probados en entornos desechables**, en PowerShell 5.1 y 7.6.6. La tarea de mantenimiento está instalada desde 10C; el agente, no. [Resultados y límites](#bloques-10a-y-10b).
- **Ensayo de 10C:** la activación, la limpieza y la vuelta atrás están **probadas en bases desechables** con PowerShell 5.1; la limpieza y la restauración, también en la 7.6.6. El [procedimiento](SERVIDOR.md#activar-0006-y-volver-atrás) está documentado. [Resultados](SERVIDOR.md#activación-limpieza-y-recuperación-ensayo-de-10c).
- **Bloque 10C, fases 1 a 3:** **completadas** el 26 de diciembre de 2026. KERASS real está activado, con `0006` y los datos anteriores idénticos. [Resultados](SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3).
- **Tarea de mantenimiento (resto de 10C):** **instalada el 26 de diciembre de 2026, sin limpieza.** El encargo la llamó «10D», pero aquí 10D sigue siendo el agente y el laboratorio. Se corrigieron antes los permisos de la carpeta del repositorio. [Guía](SERVIDOR.md#mantenimiento-programado) y [resultados](SERVIDOR.md#instalación-de-la-tarea-de-mantenimiento). Se ejecuta a su hora. **Pendiente:** ver una copia hecha por la propia tarea, que toca a las 21:20 del 26 de diciembre, y decidir sobre las notificaciones de Windows, hoy desactivadas.
- **Falta para terminar la fase 3:** el agente y el laboratorio (10D). Sin autorizar. No hay informes automáticos.
- **Informes reales:** sin autorizar. No se envió ninguno en las pruebas de la entrega 9.
- **Git:** para saber qué está guardado y publicado, consultar `git status` y `git log`.
- **KERASS real:** en marcha, con las migraciones `0001` a `0006`, la API nueva por HTTPS en `127.0.0.1:5443` y sin configuración de LEVIAIR.
- **Copias del KERASS real:** la previa a 10C, en `%LOCALAPPDATA%\KERASS-backups\antes-10c`, y la posterior a `0006`, `kerass-auto-20261225-233149`, en `automaticas`. Las dos, restauradas y comparadas. No borrarlas. La segunda está también en `posterior-0006`, fuera de la rotación.
- **LEVIAIR real:** en marcha y separado de KERASS. Se conectó para la prueba y contiene un ticket ficticio, INC-000011, que no se debe modificar ni cerrar desde KERASS.

> **No conectar el nginx de LEVIAIR real a ninguna red ni reanudar el envío sin autorización.** **Tampoco usar `docker compose up` en el KERASS real:** aplicaría cualquier migración nueva. Antes hacen falta una copia de seguridad comprobada y autorización (D-44).

## Bloques 10A y 10B

| Comprobación | Resultado |
|---|---|
| Agente, PowerShell 5.1 y 7.6.6 | 263 correctas de 263; 35 son nuevas |
| Alta y envío contra una API desechable, en las dos versiones | 30, 45 y 17 correctas, sin fallos |
| Operación del servidor, en las dos versiones | 56 de 56 |
| Mantenimiento, en las dos versiones | 41 de 41; 8 son nuevas |
| Servidor, sin cambios en su código | 793 de 793 |
| Defectos introducidos a propósito | 24 detectados de 24; dos, tras reforzar las pruebas |

**PowerShell 7.6.6:** [probada en el equipo de desarrollo](AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b), sin instalarla. Las baterías del agente y del servidor no se repitieron tras corregir los guiones de prueba, porque su código no cambió. **Sin probar en estos bloques:** instalaciones reales, tareas de Windows y el laboratorio.

**Qué queda preparado:** `Get-KerassStatus.ps1`, `Switch-KerassService.ps1`, `Invoke-KerassMaintenance.ps1 -IfDue`, `Install-KerassMaintenanceTask.ps1`, `Invoke-KerassRound.ps1` e `Install-KerassAgent.ps1`. Los dos instaladores solo validan si no se pide otra cosa.

**Qué impide hoy el agente desatendido:** el certificado solo es de confianza para el usuario, no para `LocalService`; y los informes reales no están autorizados.

**Qué no se tocó en estos bloques:** ni el KERASS real, ni LEVIAIR, ni las tareas, permisos o certificados de Windows.

Guías: [operación](SERVIDOR.md#operación) y [ejecución automática](AGENTE-POWERSHELL.md#ejecución-automática).

## Entrega 8

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas, con una base desechable | 793 correctas de 793; 23 son nuevas. Las de integración, cinco veces seguidas |
| Copias, restauración y mantenimiento | 33 comprobaciones correctas de 33 |
| Defectos introducidos a propósito | 13 detectados de 14 en la limpieza y 16 de 16 en las copias. El que falta no cambia nada: es una protección repetida |
| 50 equipos y 7 días, 100.800 informes | 186 MB. Limpiar un día, 2,6 s; copiar, restaurar y comparar, 28,8 s |
| Disco lleno | 503 mientras dura; al liberar espacio, 50 informes de 50, sin duplicados |

**Qué se ejecuta a mano:** `Invoke-KerassMaintenance.ps1`, con `-Clean` si además se quiere limpiar. La tarea y los avisos se prepararon después, en el [bloque 10A](#bloques-10a-y-10b).

**En el KERASS real:** `0006`, las imágenes y las copias están desde el bloque 10C. La limpieza no se ha usado.

**Límites**

- Copias sin cifrar y en el mismo disco.
- Los códigos de alta usados, las incidencias y los tickets no se limpian.
- La medición usa informes de ejemplo insertados en la base; no son 50 equipos enviando a la vez.
- No se ha llenado un disco real.

**Qué no se ha tocado:** la base real, sus copias, LEVIAIR, el agente y el contrato del informe. Los contenedores, redes y volúmenes desechables se retiraron; quedan las imágenes `kerass-api:mantenimiento-prueba` y `kerass-admin:mantenimiento-prueba`.

[Detalle](SERVIDOR.md#limpieza-copias-y-capacidad-entrega-8).

## Entrega 7

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas, con una base desechable | 770 correctas de 770, tres veces seguidas; 8 son nuevas |
| Defectos introducidos a propósito | 5 detectados de 5 en el servicio y 22 de 22 en la configuración de los contenedores |
| TLS | 1.0 y 1.1, rechazadas; 1.2 y 1.3, aceptadas |
| Defecto encontrado y corregido | Si PostgreSQL cancelaba una orden (`57014`), la API respondía 500 en vez de 503. Con los plazos reales: 27 de 60 envíos bloqueados antes y ninguno después |

**Aplicado:** el KERASS real tiene la corrección desde el bloque 10C, al crear de nuevo su imagen.

**Límites**

- **Posible 500 con el error `25P03` de PostgreSQL:** deducido del código. No se ha reproducido en la API ni se ha corregido.
- **Certificado:** caduca el 24 de diciembre de 2027 y no hay aviso automático. No se ha probado cómo reacciona el agente a uno caducado.
- **`deploy/Test-KerassDeployment.ps1`** revisa los archivos, no los contenedores en marcha.
- **Pruebas:** antes de las tres rondas correctas hubo fallos aislados. La causa de dos de ellos no está confirmada.

**Qué no se ha tocado:** la base real, LEVIAIR, el agente y el contrato del informe. Los recursos desechables se retiraron.

[Detalle](SERVIDOR.md#controles-de-seguridad-entrega-7).

## Entrega 6

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas, con una base desechable | 762 correctas de 762; 48 son nuevas |
| Defectos introducidos a propósito | 15 detectados de 15 |
| PostgreSQL desechable detenido, congelado y cortado de golpe | 503 mientras falta; al volver, 18 informes de 18, sin duplicados y sin reiniciar la API |
| Defectos encontrados en el servicio | Ninguno |

**Qué no se ha tocado:** la base real, LEVIAIR, el agente y el contrato del informe. Los recursos desechables se retiraron.

[Detalle](SERVIDOR.md#fallos-y-límites-entrega-6).

## Entrega 5

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas, con una base desechable | 714 correctas de 714; 21 son nuevas |
| Defectos introducidos a propósito | 13 detectados de 13 |
| `device status` en la base real | Correcto: los dos equipos ficticios, uno crítico y otro correcto |
| `report list` en la base real | Correcto: los cuatro informes ficticios |
| Contraste con PostgreSQL | Todo coincide |
| Las 12 tablas, antes y después | Idénticas |

**Cómo quedó todo:** la base de KERASS, detenida sin errores. No se arrancaron la API, el proxy ni las migraciones. LEVIAIR no se utilizó y siguió en marcha, sin cambios. No se enviaron informes ni se crearon tickets.

[Detalle](SERVIDOR.md#en-la-base-real).

## Entrega 9

| Comprobación | Resultado |
|---|---|
| **En PowerShell 5.1, en el equipo de desarrollo** | |
| Pruebas del agente | 228 correctas de 228 |
| Extremo a extremo contra la API real, con base desechable y el certificado de desarrollo | 41 correctas de 41 |
| Certificado falso, con todo desechable | 17 correctas de 17 |
| Alta contra una API con base desechable, repetida | 30 correctas de 30 |
| Defectos introducidos a propósito | 16 detectados de 16 |
| Extremo a extremo contra el KERASS real, con su base permanente | Correcto: guardado, conservado tras reiniciar y sin duplicados |
| **En PowerShell 7.6.6, en el laboratorio** | |
| Pruebas del agente | 226 correctas, 2 omitidas justificadamente y 0 fallidas |
| Alta y envío contra una API imitada | 65 correctas de 65 |

**Qué no se ha tocado:** no se enviaron informes reales. LEVIAIR no se utilizó ni se generaron tickets. La base real de KERASS solo se usó en la prueba autorizada contra el KERASS real. Los recursos desechables de las demás pruebas se retiraron.

**Privacidad:** los registros del servidor no contienen secretos ni datos personales. Con `-Verbose`, la consola local mostró rutas con el nombre del usuario de Windows: es una [limitación documentada](AGENTE-POWERSHELL.md#limitaciones).

**Criterios de aceptación:** [cumplidos](architecture/PHASE-3.md#entrega-9-envío-desde-el-agente).

**Pendiente, con autorización expresa:** probar el envío desde PowerShell 7 contra el servicio KERASS real. Contra la API real, con una base desechable, ya se ha probado. [Detalle](AGENTE-POWERSHELL.md#qué-falta-por-probar-del-envío).

**Qué queda en el equipo:** `%LOCALAPPDATA%\KERASS-iso-9`, con la ISO de la validación en PowerShell 7, sin secretos. En `%LOCALAPPDATA%\KERASS-backups`, la copia `kerass-antes-e2e-20261225-192408.dump` con su huella, anterior a la prueba contra el KERASS real; su contenido se comprobó, pero no se ha restaurado en otra base. La máquina virtual, su punto de control y las ISO se conservan: eliminarlos necesita autorización.

## Bloque 4D

| Comprobación | Resultado |
|---|---|
| Pruebas del agente, en PowerShell 5.1 | 167 correctas de 167 |
| Alta contra una API con base desechable | 30 correctas de 30 |
| Defectos introducidos a propósito | 8 detectados de 8 |
| Alta en PowerShell 7.6.6, en el laboratorio, contra una API imitada | 38 correctas de 38 |
| Pruebas automáticas del alta, en PowerShell 7.6.6 | 38 correctas de 38 |
| Alta de «Puesto ficticio 2» en el entorno real | Correcta. Tras revocarla, la API la rechaza con 401 |
| Informes y tickets creados | Ninguno |

**Qué queda en el equipo:** la carpeta `%LOCALAPPDATA%\KERASS-puesto-ficticio-2`, con el informe ficticio de la entrega 9 y dos credenciales cifradas que ya no sirven: la última y una copia de la anterior. Borrarla necesita autorización. La identidad real del equipo, en `%LOCALAPPDATA%\KERASS`, no se ha usado. También queda `%LOCALAPPDATA%\KERASS-iso`, con la ISO de la validación, sin secretos.

**Pendiente:** probar el alta desde PowerShell 7 contra el servicio real, y con una cuenta de servicio. [Detalle](AGENTE-POWERSHELL.md#validación-del-alta-en-powershell-7).

## Bloque 3B.3

### Entregas 2 a 5: entornos reales

| Entrega | Resultado |
|---|---|
| 2. Actualizar KERASS | Copia restaurada y comprobada; `0003` a `0005` aplicadas; datos anteriores iguales |
| 3. Conectar en pausa | Aislamiento, TLS, cuenta y categoría correctos, tras cambiar la contraseña |
| 4. Un ticket | INC-000011, creado una sola vez. Duplicados y recuperación, correctos |
| 5. Cierre | En pausa tras reiniciar, acceso ficticio retirado, enlace desconectado y KERASS detenido |

**Copia de seguridad previa:** `kerass-antes-0005-20261224-205619.dump`, en `%LOCALAPPDATA%\KERASS-backups`, con su huella SHA-256 al lado. Es anterior a `0003` y no contiene los datos de la entrega 4.

**Imágenes,** hasta el bloque 10C: `kerass-api:dev` y `kerass-admin:dev` eran las `3b3-prueba`, comprobadas archivo por archivo con el commit `3039cdd`. Las anteriores conservan la etiqueta `antes-3b3`. Compilar de la forma habitual volverá a descargar los mismos paquetes de NuGet: hay que avisar antes.

**Qué falta fuera de 3B.3:** las entregas pendientes de 3A. El agente ya puede enviar informes (entrega 9), pero los reales no están autorizados y el envío de tickets sigue en pausa. Las [limitaciones](INTEGRACION-LEVIAIR.md#limitaciones) están en la guía.

### Entrega 1: preparación con la copia

| Comprobación | Resultado |
|---|---|
| Pruebas de siempre y nuevas | 667 y 26, todas correctas |
| Integración con la copia | 69 correctas de 69 |
| Despliegue contra la copia | 71 comprobaciones correctas |
| Defectos introducidos a propósito | 7 detectados de 7 |

**Recursos conservados**, además de los de 3B.2, todo detenido:

- Proyecto de Docker `kerass-itsm-prueba`: contenedores, 4 redes y 4 volúmenes.
- Imágenes `kerass-api`, `kerass-admin` y `kerass-leviair-tests` con la etiqueta `3b3-prueba`.
- La carpeta `itsm` dentro de la de la copia, con claves ficticias.

## Bloque 3B.2

| Comprobación | Resultado |
|---|---|
| Integración con la copia | 69 pruebas correctas de 69 |
| Pruebas de siempre | 667 correctas de 667 |
| Defectos introducidos a propósito | 10 detectados de 10 |
| Base MySQL de la copia, con todas las ejecuciones | 129 tickets ficticios y 129 referencias distintas |
| Recorrido final, con reinicios | 6 encargos, 6 tickets y 0 duplicados |

**Limitaciones pendientes**

- Los tickets críticos llegan a LEVIAIR como **P3 (media)**. Se acepta de forma provisional.
- Se ha probado el código de un commit en modo desarrollo, no la instalación real, el correo ni la carga.

**Recursos conservados.** Todo está detenido y nada se ha borrado. Eliminarlo necesita autorización:

- Contenedores, 3 redes y 2 volúmenes, con el prefijo `kerass-leviair-copia`. La entrega 1 de 3B.3 ha añadido contenedores.
- 3 imágenes: `kerass-api`, `kerass-leviair-proxy` y `kerass-leviair-tests`, con la etiqueta `3b2-prueba`.
- La carpeta `%LOCALAPPDATA%\KERASS-leviair-copia`, con claves y certificados ficticios. No debe entrar en Git.

## Bloque 3B.1

> Desde aquí, este documento es un historial de 3B.1. Sus contenedores e imágenes de prueba ya se borraron y sus commits están publicados. Para repetir un recorrido conviene usar los scripts de [3B.2](PRUEBA-LEVIAIR.md#cómo-ejecutarla).

| Entrega | Contenido | Estado |
|---|---|---|
| A | Incidencias: apertura, cierre con dos informes correctos seguidos, encargos | Implementada |
| B | Cola, adaptador de LEVIAIR y simulador | Implementada |
| C | Tarea de envío, órdenes de administración y documentación | Implementada; recorrido real por HTTPS correcto |

El funcionamiento está en la [guía del servicio](SERVIDOR.md#incidencias) y las decisiones, en [D-46](architecture/DECISIONS.md#d-46-incidencias-y-envío-de-tickets).

## Archivos de 3B.1

21 modificados y 20 nuevos, contando este documento. Están en el commit `e0acb1d`, ya publicado. No hay cambios en `agent/` ni en `contracts/`.

**Modificados**

- `CLAUDE.md`
- `README.md`
- `deploy/db/tests/migrate-with-data.sh`
- `docs/SERVIDOR.md`
- `docs/VISION.md`
- `docs/architecture/DECISIONS.md`
- `docs/architecture/OVERVIEW.md`
- `docs/architecture/PHASE-3.md`
- `docs/architecture/SECURITY.md`
- `server/Dockerfile`
- `server/Kerass.Server.slnx`
- `server/src/Kerass.Admin/AdminCli.cs`
- `server/src/Kerass.Api/AgentServices.cs`
- `server/src/Kerass.Api/Kerass.Api.csproj`
- `server/src/Kerass.Storage/DeviceAdministration.cs`
- `server/src/Kerass.Storage/Kerass.Storage.csproj`
- `server/src/Kerass.Storage/ReportStore.cs`
- `server/tests/Kerass.IntegrationTests/IsolationTests.cs`
- `server/tests/Kerass.IntegrationTests/Kerass.IntegrationTests.csproj`
- `server/tests/Kerass.IntegrationTests/TestApi.cs`
- `server/tests/Kerass.IntegrationTests/UpgradeTests.cs`

**Nuevos**

- `deploy/db/migrations/0003_incidents.sql`
- `deploy/db/migrations/0004_tickets.sql`
- `server/src/Kerass.Api/Tickets.cs`
- `server/src/Kerass.Core/IncidentRules.cs`
- `server/src/Kerass.Core/TicketText.cs`
- `server/src/Kerass.Itsm/ITicketPlatform.cs`
- `server/src/Kerass.Itsm/Kerass.Itsm.csproj`
- `server/src/Kerass.Itsm/LeviairPlatform.cs`
- `server/src/Kerass.Storage/AdminOperations.cs`
- `server/src/Kerass.Storage/Commands.cs`
- `server/src/Kerass.Storage/IncidentAdministration.cs`
- `server/src/Kerass.Storage/IncidentTracker.cs`
- `server/src/Kerass.Storage/TicketQueue.cs`
- `server/tests/Kerass.IntegrationTests/IncidentTests.cs`
- `server/tests/Kerass.IntegrationTests/TestIncidents.cs`
- `server/tests/Kerass.IntegrationTests/TicketTests.cs`
- `server/tests/Kerass.LeviairSimulator/Kerass.LeviairSimulator.csproj`
- `server/tests/Kerass.LeviairSimulator/Simulator.cs`
- `server/tests/Kerass.UnitTests/IncidentRulesTests.cs`
- `docs/ESTADO-TRABAJO.md`

## Pruebas

| Prueba | Estado |
|---|---|
| Defectos introducidos a propósito | 32 detectados de 32 |
| Imágenes definitivas (`3b-prueba`) | Compiladas con el código actual y ejecutadas |
| **Batería completa con la imagen definitiva** | **667 correctas de 667:** 294 unitarias y 373 de integración |
| **Recorrido por HTTPS matando la API durante un envío** | **Correcto:** 6 encargos, 6 tickets y 0 duplicados |

## Migraciones y bases de datos

| Base | Migraciones | Contenido |
|---|---|---|
| Real, `kerass-db-1`, en el volumen `kerass_database` | `0001` a `0006` | 1 organización, 2 equipos sin acceso, 4 informes, 1 incidencia abierta, 1 encargo enviado y 21 entradas de auditoría; todo ficticio |
| Desechable, `kerass-tests-db-1`, en memoria | Ninguna: se vacía al detenerla | Datos ficticios, que se crean de nuevo en cada prueba |

La API real, `kerass-api-1`, usa la imagen creada en el bloque 10C y se recreó solo con `compose.yaml`: **no tiene la configuración de LEVIAIR ni acceso a sus redes**. Para volver a conectarla hay que usar `compose.itsm.yaml`, con autorización.

## Contenedores, imágenes y servicios

| Contenedor | Estado | Después de reiniciar el equipo |
|---|---|---|
| `kerass-db-1` y `kerass-api-1` | En marcha. Se detienen y arrancan con `Switch-KerassService.ps1` | Arrancan al abrir Docker Desktop, salvo que se detuvieran a mano; configurado, sin probar en los reales |
| `kerass-itsm-proxy-1` | Detenido y desconectado de LEVIAIR | No arranca solo |
| `kerass-migrate-1`, `kerass-certificate-1` y `kerass-itsm-certificate-1` | Terminados | No arrancan solos |
| Los de las copias, `kerass-leviair-copia*` y `kerass-itsm-prueba*` | Detenidos | No arrancan solos |
| Los de la prueba del alta, `kerass-agent-prueba*` | No quedan: se retiran al terminar | – |
| Seis de LEVIAIR: `worker`, `nginx`, `php`, `mysql`, `node` y `mailpit` | En marcha | Arrancan al abrir Docker Desktop |

| Imagen | Para qué |
|---|---|
| `kerass-api:dev` y `kerass-admin:dev` | Las que usa el entorno real, creadas en el bloque 10C |
| Etiqueta `antes-10c` | La versión anterior, para volver atrás. No borrarlas |
| `kerass-tests:dev` y `kerass-certificate:dev` | Pruebas y creación del certificado |
| Etiqueta `mantenimiento-prueba` | Pruebas y medición de la entrega 8 |
| Etiquetas `antes-3b3`, `3b2-prueba` y `3b3-prueba` | Versión anterior y validación de 3B.2 y 3B.3 |

No queda ninguna prueba ni espera en segundo plano. Limpiar contenedores, imágenes, volúmenes o cachés necesita autorización.

## Cómo retomar el trabajo

Todas las órdenes se ejecutan en **Git Bash**, desde la carpeta del repositorio. **Los pasos 3 a 5 ya están hechos** y son parte del historial de 3B.1: sus imágenes `3b-prueba` y sus contenedores se borraron, así que no se pueden repetir tal cual.

### 1. Comprobar el punto de partida

Abrir Docker Desktop y esperar a que termine de arrancar. **Al abrirlo arrancan también los contenedores de LEVIAIR.** Después:

```bash
git status --short --branch      # cambios sin commit y commits sin publicar
git log -3 --format='%h %s'      # debe incluir bf1c6a8
powershell -NoProfile -Command "'{0:N2} GiB libres' -f ((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB)"
```

**Con menos de 1,8 GiB, no seguir.** Hay que repetir la última orden durante cualquier prueba intensiva y detenerla si baja de ese valor.

### 2. Comprobar la base real, si hace falta

Si está detenida, esto la arranca sin aplicar migraciones:

```bash
docker start kerass-db-1
docker exec kerass-db-1 psql -U postgres -d kerass -Atc "SELECT name FROM schema_migrations ORDER BY name"
```

Deben aparecer seis, de `0001_initial.sql` a `0006_retention.sql`. Para usar también la API: `docker start kerass-api-1`. Las pruebas no necesitan ninguna de las dos.

### 3. Batería completa con la imagen definitiva

```bash
export MSYS_NO_PATHCONV=1
docker start kerass-tests-db-1
until [ "$(docker inspect -f '{{.State.Health.Status}}' kerass-tests-db-1)" = healthy ]; do sleep 1; done
docker start -a kerass-tests-migrate-1
docker run --name kerass-tests-final3b --network kerass_test --memory 1g --cap-drop ALL \
  --security-opt no-new-privileges -e KERASS_CONTRACTS_DIR=/contracts -e KERASS_TEST_DB_HOST=tests-db \
  -v "$(pwd -W)/contracts:/contracts:ro" kerass-tests:3b-prueba
echo "código $?"
```

Lo correcto es código 0, sin fallos ni omisiones. Para detenerla: `docker stop kerass-tests-final3b`. Para repetirla hay que ejecutar antes `docker restart kerass-tests-db-1` y usar otro nombre de contenedor.

Si el código cambia, las imágenes dejan de valer y hay que compilarlas otra vez, de una en una para gastar menos memoria.

### 4. Recorrido por HTTPS

Los scripts del [anexo](#anexo-scripts-del-recorrido-por-https) se guardan fuera del repositorio, en `%LOCALAPPDATA%\KERASS-prueba-3b1`, con el nombre indicado y finales de línea LF. Primero se crea un certificado de prueba, que no se instala en Windows:

```bash
export MSYS_NO_PATHCONV=1
W="$(cygpath -m "$LOCALAPPDATA")/KERASS-prueba-3b1"
mkdir -p "$W/cert4c"
# Guardar aquí run3b.sh, e2e3b.sh y codes.js, y después:
docker run --network none --tmpfs /tmp -e HOME=/tmp -e DOTNET_CLI_HOME=/tmp -v "$W/cert4c:/certificates" \
  --name kerass-tests-cert3b kerass-certificate:dev
bash "$W/run3b.sh"
docker stop kerass-tests-api3b kerass-tests-sim3b kerass-tests-db-1
```

Tarda unos 5 minutos: la reserva de un envío interrumpido caduca a los 2 minutos y 45 segundos. Necesita Node.js en Windows.

**Resultado correcto**

- `ready 200` al empezar, tras reiniciar la API y al reanudar la base. Con la base congelada, 503.
- Las cuatro altas, 201. Todos los informes, 202.
- El informe repetido deja dos tickets: contiene dos problemas críticos distintos.
- Al matar la API hay un encargo en `sending`.
- Al final, **6 tickets, 6 referencias distintas y 0 duplicados**.
- En los registros, `secretos: api 0, base 0`.

### 5. Terminar

1. Base real y LEVIAIR: comprobados tras la validación, sin cambios.
2. Revisión del usuario: hecha. Los [resultados](SERVIDOR.md#incidencias-y-tickets-bloque-3b1) están anotados.
3. Hecho después: publicación de los commits y limpieza de los recursos de 3B.1. También la aplicación de `0003` y `0004` a la base real, en la entrega 2 de 3B.3.

**Sin autorizar:** el envío de informes reales, la limpieza en la base real, el agente y el bloque 10D, volver a conectar con el LEVIAIR real, y hacer commits, push, etiquetas o releases.

## Anexo: scripts del recorrido por HTTPS

Son los que se usaron en la validación. Para repetirla hay que cambiar antes los nombres de los contenedores, porque los anteriores siguen ahí. Usan solo cuentas y contraseñas ficticias.

### run3b.sh

```bash
# Se ejecuta desde la raíz del repositorio, en Git Bash.
set -u
W="$(cygpath -m "$LOCALAPPDATA")/KERASS-prueba-3b1"; R="$(pwd -W)"
[ -f "$R/contracts/report.schema.json" ] && [ -f "$W/cert4c/kerass.pem" ] || { echo "Falta el certificado o no es la carpeta del repositorio"; exit 1; }
export MSYS_NO_PATHCONV=1
A=kerass-tests-api3b; I=kerass-tests-sim3b; D=kerass-tests-db-1; O=aaaaaaaa-0000-4000-8000-000000000001
q() { docker exec $D psql -U postgres -d kerass -Atc "$1"; }
s() { docker exec $I sh /e2e.sh "$@"; }
until_() { for n in $(seq 1 $1); do [ "$(eval "$2")" = "$3" ] && { echo "$4: a los $n s"; return; }; sleep 1; done; echo "$4: NO, $(eval "$2")"; }
ram() { powershell -NoProfile -Command "'RAM libre {0:N2} GiB' -f ((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1MB)"; }
docker restart $D >/dev/null; until [ "$(docker inspect -f '{{.State.Health.Status}}' $D)" = healthy ]; do sleep 1; done
docker start -a kerass-tests-migrate-1 2>&1 | tail -1
node $W/codes.js
docker exec -i -e PGPASSWORD=prueba-administracion $D psql -q -o /dev/null -h 127.0.0.1 -U kerass_admin -d kerass --single-transaction -v ON_ERROR_STOP=1 < $W/seed.sql
docker run -d --name $I --network kerass_test --cap-drop ALL --security-opt no-new-privileges --memory 256m --user 1654 -v "$W/cert4c:/cert:ro" -v "$W/e2e3b.sh:/e2e.sh:ro" -v "$R/contracts:/contracts:ro" --entrypoint dotnet kerass-tests:3b-prueba tests/Kerass.LeviairSimulator/bin/Release/net10.0/Kerass.LeviairSimulator.dll /tmp/tickets.jsonl 9000 >/dev/null
docker run -d --name $A --network container:$I --read-only --tmpfs /tmp --cap-drop ALL --security-opt no-new-privileges --memory 256m --cpus 1 --pids-limit 100 -v "$W/cert4c:/certificates:ro" \
 -e ASPNETCORE_HTTP_PORTS= -e ASPNETCORE_HTTPS_PORTS=8443 -e Kestrel__Certificates__Default__Path=/certificates/kerass.pem -e Kestrel__Certificates__Default__KeyPath=/certificates/kerass.key \
 -e "ConnectionStrings__Kerass=Host=tests-db;Database=kerass;Username=kerass_api;Password=prueba-api;Maximum Pool Size=10;Timeout=2;Command Timeout=5;GSS Encryption Mode=Disable" \
 -e Itsm__OrganizationId=$O -e Itsm__BaseAddress=http://127.0.0.1:9000 -e Itsm__Email=kerass@ficticio.test -e Itsm__Password=clave-ficticia-del-simulador -e Itsm__CategoryId=3 kerass-api:3b-prueba >/dev/null
sleep 3; ram; r=$(s ready); echo "$r"; [ "$r" = "ready 200" ] || { echo "Sin conexión: se detiene"; exit 1; }
s enroll
echo "--- 1. informe critico repetido"
s send 1 1 report-problems; s send 1 1 report-problems; s send 1 1 report-problems
until_ 30 's count' 2 'dos tickets (dos hallazgos criticos)'
echo "--- 2. muerte de la API con el ticket creado y sin respuesta"
s fault create '{"Kind":5,"DelayMs":12000}'
s send 2 2 report-problems
until_ 30 's count' 3 'ticket creado, respuesta pendiente'
docker kill $A >/dev/null; echo "API muerta; encargos: $(q "SELECT string_agg(state||' '||n, ', ' ORDER BY state) FROM (SELECT state, count(*) n FROM tickets GROUP BY state) x")"
sleep 13; docker start $A >/dev/null; sleep 3; s ready
echo "--- 3. con el envio detenido, los informes se guardan; base congelada 12 s"
s send 3 3 report-problems
docker pause $D >/dev/null; sleep 12; s ready; docker unpause $D >/dev/null; sleep 2; s ready
s send 4 4 report-ok
docker stats --no-stream --format 'memoria {{.Name}} {{.MemUsage}}' $A $I $D; ram
until_ 230 "q \"SELECT count(*) FROM tickets WHERE state = 'sent'\"" 6 'los seis encargos enviados'
echo "tickets $(s count), referencias distintas $(q "SELECT count(DISTINCT external_id) FROM tickets"), duplicados $(q "SELECT count(*) FROM tickets WHERE duplicated")"
s tickets | sort | uniq -c
echo "--- 4. herramienta"
for o in "incident list" "ticket list" "itsm status"; do docker run --name "kerass-tests-admin3b-${o%% *}" --network kerass_test --read-only --tmpfs /tmp --cap-drop ALL --memory 128m -e "ConnectionStrings__Kerass=Host=tests-db;Database=kerass;Username=kerass_admin;Password=prueba-administracion;Maximum Pool Size=1;GSS Encryption Mode=Disable" kerass-admin:3b-prueba $o --organization $O | head -9; done
echo "--- 5. registros"
docker logs $A 2>&1 | grep -oE '(Ticket: )?resultado [a-z_]+' | sort | uniq -c
echo "secretos: api $(docker logs $A 2>&1 | grep -cE 'kerass_(agent|enroll)_|prueba-api|clave-ficticia|ficticio.test|KERASS-|-4000-8000-'), base $(docker logs $D 2>&1 | grep -cE 'kerass_(agent|enroll)_|prueba-api|clave-ficticia|KERASS-|-4000-8000-')"
ram
```

### e2e3b.sh

```bash
# Dentro del contenedor del simulador, con la API en la misma red.  $1 = paso
cd /tmp; U=https://localhost:8443/api/v1/agent; P=/cert/kerass.pem
send() { sed "s/11111111-1111-4111-8111-111111111111/$(printf '%08x' $1)-0000-4000-8000-000000000001/; s/\"report_id\": *\"[^\"]*\"/\"report_id\":\"$(printf '00000000-0000-4000-8000-%012x' $2)\"/" /contracts/examples/$3.json > r
  curl -s --cacert $P -o /dev/null -w "$3 equipo $1: %{http_code} en %{time_total} s\n" -H "Authorization: Bearer $(cat cred$1)" -H 'Content-Type: application/json' --data-binary @r $U/reports; }
case $1 in
 enroll) i=0; head -4 /cert/codes | while read c; do i=$((i+1)); curl -s --cacert $P -w '%{http_code} ' -o b -H "Authorization: Bearer $c" -H 'Content-Type: application/json' -d "{\"installation_id\":\"$(printf '%08x' $i)-0000-4000-8000-000000000001\"}" $U/enroll; sed 's/.*"credential":"\([^"]*\)".*/\1/' b > cred$i; done; echo altas;;
 send) send $2 $3 $4;;
 fault) curl -s -H 'Content-Type: application/json' -d "$3" http://127.0.0.1:9000/simulator/faults/$2;;
 tickets) curl -s http://127.0.0.1:9000/simulator/tickets | grep -o '"title":"[^"]*"' | sed 's/KERASS-[0-9A-Z]*/REF/';;
 count) curl -s http://127.0.0.1:9000/simulator/tickets | grep -o '"title"' | wc -l;;
 ready) curl -s --cacert $P -o /dev/null -w 'ready %{http_code}\n' https://localhost:8443/health/ready;;
esac
```

### codes.js

```js
// Nueve equipos ficticios con su código, para la base desechable. Escribe el SQL en seed.sql y los códigos en cert4c/codes.
const c = require("crypto"), fs = require("fs"), path = require("path");
const o = "aaaaaaaa-0000-4000-8000-000000000001";
let sql = `SELECT set_config('kerass.organization_id','${o}',true);INSERT INTO organizations(id,name) VALUES('${o}','Ficticia');\n`;
const codes = [];
for (let i = 1; i <= 9; i++) {
  const d = `bbbbbbbb-0000-4000-8000-00000000000${i}`, k = "kerass_enroll_" + c.randomBytes(32).toString("base64url");
  codes.push(k);
  sql += `INSERT INTO devices(id,organization_id,alias) VALUES('${d}','${o}','Puesto');INSERT INTO enrollment_codes(organization_id,device_id,code_hash) VALUES('${o}','${d}',decode('${c.createHash("sha256").update(k).digest("hex")}','hex'));\n`;
}
fs.writeFileSync(path.join(__dirname, "cert4c", "codes"), codes.join("\n") + "\n");
fs.writeFileSync(path.join(__dirname, "seed.sql"), sql);
```
