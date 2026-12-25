# KERASS

La referencia funcional del proyecto es la visión:

@docs/VISION.md

## Estado actual

- **Implementado:** fase 1, el agente de diagnóstico local en PowerShell (`agent/`).
- **Fase 1 cerrada documentalmente.**
- **Fase 2 cerrada documentalmente (D-33):** laboratorio montado y agente validado en Windows 10 22H2 con PowerShell 5.1 y 7.6.6. Resultados y limitaciones en `docs/AGENTE-POWERSHELL.md`.
- **Pruebas automáticas del agente:** 228 correctas en PowerShell 5.1. En la 7.6.6, en el cliente del laboratorio: 226 correctas, 2 omitidas justificadamente y 0 fallidas; y las 65 de alta y envío contra una API imitada, todas correctas. El envío al servicio KERASS real está validado en la 5.1, con un informe ficticio. **En PowerShell 7 no se ha probado contra la API real:** requiere autorización.
- **No validado en Windows 11:** aplazado hasta disponer de hardware compatible, sin eludir sus requisitos (D-32). No afirmar lo contrario hasta tener resultados.
- **Fase 3 sin terminar; 3A y 3B en progreso:** entrega 1 completada, revisada y aprobada. Es el esqueleto de `server/` y `deploy/`; guía en `docs/SERVIDOR.md`. Están aprobadas su organización y sus tecnologías (D-01, D-06, D-07, D-15 y D-34 a D-50). La propuesta y las entregas están en `docs/architecture/PHASE-3.md`. La compatibilidad básica de .NET 10 y PostgreSQL 18 está comprobada en el equipo de desarrollo; no se ha probado la carga. De la entrega 2 están completados el bloque 2B, probado y aprobado (`server/src/Kerass.Core/`, un validador; guía en `docs/SERVIDOR.md`) y el bloque 2A, probado y cerrado documentalmente: `contracts/report.schema.json`, `contracts/invalid/` y sus pruebas; guía en `docs/CONTRATO.md`. El bloque 2C está completado, probado y aprobado: la ruta provisional `POST /api/v1/agent/reports/validate` valida un informe ficticio y **no lo guarda** (D-39); se retiró en 4C. El bloque 2D, resistencia a entradas hostiles (D-40), está completado, probado y aprobado. El bloque 2E está completado: un único informe real validado, sin guardarlo (D-41). **Esa excepción está agotada: no enviar más informes reales.** La entrega 3 (D-42) está completada, probada (396 pruebas) y aprobada: PostgreSQL con aislamiento por filas y `Kerass.Storage`, que guarda sin duplicados. El diseño de la entrega 4, identidad de los equipos, está aprobado (D-43), y cada bloque (4A a 4D) necesita su autorización. **4A validado y cerrado:** la API solo atiende HTTPS, en `127.0.0.1:5443`, y Windows confía en el certificado, solo para el usuario actual (403 pruebas correctas). El diseño de 4B está aprobado (D-44) y dividido en 4B.1 a 4B.4. **4B implementado y aplicado al entorno del usuario** (`0002_identity.sql` y la herramienta `Kerass.Admin`, 498 pruebas correctas). **4B cerrado.** **4C aprobado, probado en bases desechables (D-45, 527 pruebas correctas) y aplicado al entorno del usuario en 3B.3:** `POST /api/v1/agent/enroll` da de alta y `POST /api/v1/agent/reports` autentica, valida y guarda. La ruta provisional ya no existe. **3B.1 aprobado y cerrado, validado con el simulador (D-46, 667 pruebas correctas) y aplicado al entorno del usuario en 3B.3.** Incluye incidencias, encargos y envío a un LEVIAIR **simulado** (`0003`, `0004`, `Kerass.Itsm`). **3B.2 aprobado y cerrado (D-47):** integración validada con una copia aislada del código de LEVIAIR (69 pruebas; guía en `docs/PRUEBA-LEVIAIR.md`). **3B.3 aprobado y cerrado (D-48), entregas 1 a 5.** La base real está en `0005`. Se creó un único ticket ficticio en el LEVIAIR real, INC-000011: no modificarlo ni cerrarlo. KERASS está detenido, en pausa y desconectado de LEVIAIR. Guía en `docs/INTEGRACION-LEVIAIR.md`. **4D implementado, validado en PowerShell 5.1 y 7.6.6 y cerrado (D-49); en la 7.6.6, contra una API imitada:** `agent/Register-KerassAgent.ps1` da de alta el equipo y guarda la credencial con DPAPI, **sin enviar informes**. 167 pruebas del agente, 30 contra una API desechable y un alta ficticia en el entorno del usuario, ya revocada. Guía en `docs/AGENTE-POWERSHELL.md`. **Entrega 9 completada y validada en PowerShell 5.1 y, contra una API imitada, en la 7.6.6 (D-50):** `Invoke-KerassAgent.ps1 -Queue` deja el informe en una cola local y `agent/Send-KerassReport.ps1` la envía a mano. 228 pruebas del agente, 41 de extremo a extremo y 17 con un certificado falso, todo con informes ficticios, sin LEVIAIR ni la base real. Después, una prueba autorizada contra el KERASS real con «Puesto ficticio 2» y un informe sintético: guardado, conservado tras reiniciar y sin duplicados; credencial revocada. `-Verbose` muestra rutas con el usuario de Windows: no compartir esa salida sin revisarla. **Los informes reales siguen sin autorizarse.** Lo demás, sin implementar. Las entregas siguientes no están autorizadas.
- **Sin implementar:** el resto de la fase 3 (envío programado, y limpieza y copias automáticas de la base), las fases 4 y 5, y el panel. Los documentos de `docs/architecture/` describen un diseño, no funciones existentes.

La hoja de ruta oficial tiene **cinco fases** y está en la visión. El diseño es trabajo preparatorio, no una fase. La fase 3 se organiza internamente en 3A (servicio central) y 3B (integración con LEVIAIR), y no termina hasta completar 3B. El panel no tiene fase asignada.

Guía del agente: `docs/AGENTE-POWERSHELL.md`. Decisiones y diferencias entre diseño y código: `docs/architecture/DECISIONS.md`.

## Qué se puede hacer

- **Permitido:** mantener el agente existente: corregir errores, mejorar sus pruebas y su documentación.
- **Requiere autorización previa del usuario:** iniciar otra fase, añadir funcionalidades importantes, recopilar datos nuevos, cambiar el contrato JSON, instalar dependencias o modificar decisiones de arquitectura aprobadas.
- No cambiar las cinco fases ni su orden.

## Reglas de la fase 3

- Cada entrega necesita autorización expresa; autorizar una no autoriza la siguiente.
- Tras cambiar el servidor, ejecutar `docker compose -f deploy/compose.yaml run --rm --build tests` y comunicar el resultado real.
- `server/global.json` fija solo el SDK. El ejecutor de pruebas lo aporta `xunit.v3`, con versión exacta en el proyecto de pruebas.
- Antes de descargar o instalar algo, presentar componente, procedencia, finalidad y espacio aproximado, y esperar autorización (D-36).
- Compilar y probar con el SDK de .NET en contenedor, sin instalarlo en Windows (D-35).
- Arquitectura sencilla: sin workers, colas ni servicios adicionales hasta que haya una necesidad concreta (D-01).
- El equipo tiene 16 GB de RAM: no mantener encendidas máquinas virtuales que no se usen. Al abrir Docker Desktop arrancan solos los contenedores de LEVIAIR: avisar y no detenerlos ni modificarlos sin autorización.
- El esquema acepta solo la versión 1.0 y describe lo que el agente hace, sin restricciones que no garantice (D-37). `Kerass.Core` interpreta ese mismo esquema, incrustado al compilar: no repetir sus reglas en C# (D-38). Si el esquema usa una construcción nueva, hay que ampliar el intérprete; mientras tanto, falla al cargar. Los errores no pueden contener valores ni nombres recibidos. Mejoras pendientes en `docs/CONTRATO.md`. `JsonSchema.Net` se queda en la 8.0.5, solo en pruebas.
- Toda ruta exige credencial salvo salud y alta. La credencial se comprueba en cada petición, sin caché, y otra vez en la transacción que guarda (D-45). Solo datos ficticios. Los errores HTTP se definen únicamente en `HttpError.cs`. En los registros solo van resultado, tamaño y duración; de un error 500, también el tipo de excepción y el método, nunca el mensaje (D-40).
- Base de datos (D-42): `Npgsql` y SQL propio, sin Entity Framework. Toda tabla con datos lleva `organization_id` y RLS con `FORCE`; el contexto se fija por transacción con `set_config(..., true)`. No modificar una migración aplicada: añadir otra. No publicar el puerto de PostgreSQL ni mostrar `deploy/.env`. `docker compose down -v` borra los datos: no usarlo sin autorización.
- Identidad (D-43): HTTPS directo en la API, sin Caddy. No volver a publicar HTTP ni usar opciones que ignoren errores de certificado. Instalar otro certificado en Windows requiere autorización en ese momento; el actual caduca el 24 de diciembre de 2027. La API sigue solo en `127.0.0.1`, también para probar el agente. Nunca crear una ficha de equipo automáticamente.
- Alta en el agente (D-49): solo `agent/src/Kerass.Server.psm1` puede usar la red y el diagnóstico no lo carga; una prueba lo comprueba. No pasar secretos en claro a funciones ni cmdlets. Tras cambiar el alta, ejecutar también `.\deploy\agent-test\Test-KerassEnrollment.ps1`. Para PowerShell 7, `Test-KerassEnrollmentOffline.ps1`, que cubre el alta y el envío, en el laboratorio: la ejecuta el usuario. La ISO se crea con `New-KerassTransferIso.ps1` desde un commit; su lista de archivos permitidos es fija a propósito. Nunca usar la identidad real de `%LOCALAPPDATA%\KERASS` en pruebas: indicar siempre `-DataDirectory`.
- Bloque 4B (D-44): aplicar una migración nueva al entorno del usuario requiere autorización y una copia de seguridad restaurada antes en una base desechable; `docker compose up` aplica las pendientes. `docker compose run admin` se conecta a la base real: la organización `Pruebas` es ficticia y se queda. Las copias van en `%LOCALAPPDATA%\KERASS-backups`, nunca en Git. Auditoría inmutable y confirmada en la misma transacción que cada operación; alta completamente atómica. Toda operación sobre un equipo bloquea primero su ficha (`SELECT ... FOR UPDATE`). La lógica de equipos va en `Kerass.Storage`, sin tocar `Kerass.Core`.
- Tras las pruebas, retirar su base: `docker compose -f deploy/compose.yaml --profile test rm -sf tests-db tests-migrate`.
- Incidencias y tickets (D-46): la base real está en `0005`; `docker compose up` aplicaría cualquier migración nueva. Para pruebas, los únicos destinos permitidos son `Kerass.LeviairSimulator` y la copia aislada de `deploy/leviair-copy/`: no conectar con el LEVIAIR real sin autorización ni añadir `Itsm__*` a `compose.yaml`. Ante un resultado dudoso, buscar la referencia antes de crear. Una incidencia solo se cierra con una prueba de que está bien, nunca por ausencia. En tickets y registros no van objetos que no sean discos o servicios, identificadores ni nombres DNS.
- Copia de LEVIAIR (D-47): sin puertos publicados, redes ni volúmenes compartidos; `check-isolation.sh` debe pasar antes de usarla. Sus proyectos de prueba quedan fuera de `Kerass.Server.slnx`. Los tickets llegan como P3: limitación aceptada de forma provisional.
- Conexión con LEVIAIR (D-48): no usar `compose.itsm.yaml` con el proyecto real, ni `docker network connect` con contenedores de LEVIAIR real, ni reanudar el envío, sin autorización expresa. Cada arranque de la API empieza en pausa; solo reanuda una persona y lo acumulado se autoriza uno a uno: no relajarlo. El proxy admite solo cinco operaciones; si el adaptador necesita otra, se añade a `deploy/itsm/nginx.conf` y se repite `itsm-test.sh`.
- Envío de informes (D-50): solo entra en la cola lo que se pide con `-Queue`; el diagnóstico sigue sin usar la red. Un fallo temporal nunca aparta un informe, sin máximo de intentos. No ampliar la caducidad de 24 horas: el servidor toma por actual un informe de más de 25. Tras cambiar la cola o el envío, ejecutar también `.\deploy\agent-test\Test-KerassDelivery.ps1`, con y sin `-TrustedCertificate`. Nunca enviar informes reales.
- No empezar la entrega 10 ni modificar el agente o el contrato, sin autorización.

## Seguridad y privacidad

- El agente solo lee: no repara, no modifica el equipo y no ejecuta comandos recibidos de fuera.
- No necesita permisos de administrador. El diagnóstico no envía el informe a ningún sitio: solo lo hace `Send-KerassReport.ps1`, a mano, con alta previa y desde la cola. El alta solo envía el código y el identificador aleatorio de la instalación.
- El informe no incluye nombres de equipo o usuario, direcciones IP o MAC, números de serie, rutas, líneas de comandos, contenido de eventos ni credenciales.
- Los campos nuevos quedan excluidos por defecto: solo salen los de la lista permitida en `agent/src/Kerass.Report.psm1`.
- No subir informes reales al repositorio, que es público. Los ejemplos de `contracts/examples/` son ficticios.

## Reglas de trabajo

- No crear ramas, commits, etiquetas ni releases, ni hacer push, sin consultar antes.
- No modificar LEVIAIR ni otros repositorios.
- No presentar como terminado o probado lo que no lo está, tampoco en el README.
- Tras cambiar el agente, ejecutar `.\agent\tests\Invoke-KerassTests.ps1` y comunicar el resultado real.
- Guardar los archivos `.ps1` y `.psm1` en UTF-8 con BOM: PowerShell 5.1 lo necesita para leer bien las tildes.
- La documentación se escribe en español.
