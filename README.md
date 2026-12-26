# KERASS

Plataforma de monitorización, diagnóstico y automatización de incidencias IT orientada a entornos empresariales.

> **Estado: fases 1 y 2 cerradas documentalmente.** Hay un agente de diagnóstico local en PowerShell, probado únicamente en Windows 10, con PowerShell 5.1 y 7.6.6. **Todavía no está validado en Windows 11:** se ha aplazado hasta disponer de hardware compatible. La fase 3 está en progreso y sin terminar: existe un servicio central mínimo que da de alta equipos y guarda sus informes, **probado solo con datos ficticios**. El agente puede darse de alta en él, comprobado en PowerShell 5.1 y 7.6.6, y enviarle informes ficticios a mano, comprobado en la 5.1 contra el servicio real y en la 7.6.6 contra una API con una base desechable. **El envío de informes reales todavía no está autorizado.** La creación de tickets en LEVIAIR se ha probado con una copia aislada y con un único ticket ficticio en el real; está desconectada. El resto de KERASS (panel, reparaciones e IA) no está implementado.

## Qué es KERASS

KERASS se plantea como una ayuda para los departamentos IT: detectar problemas en los equipos informáticos, identificar sus posibles causas, generar incidencias automáticamente y facilitar su resolución mediante acciones controladas.

El proyecto combina administración de sistemas, redes, automatización, desarrollo de software, seguridad e inteligencia artificial. También es un proyecto práctico de aprendizaje en esas áreas.

## Objetivos

- Detectar problemas en los equipos y facilitar la identificación de su causa.
- Generar incidencias automáticamente cuando se detecte un problema relevante.
- Facilitar la reparación mediante acciones autorizadas, con aprobación humana y registro de resultados.
- Integrarse con plataformas ITSM sin depender de una en concreto.
- Mantener una arquitectura segura, ampliable y sin complejidad innecesaria.

## Qué funciona hoy

El agente local lee el estado de un equipo Windows, aplica reglas y guarda un informe JSON en ese mismo equipo.

- **Recopila** CPU, memoria RAM, espacio y salud del disco, servicios, adaptador de red, puerta de enlace, conectividad y resolución DNS.
- **Avisa** de poco espacio o memoria, disco no saludable, servicios detenidos y fallos de red o DNS. Se pueden configurar los umbrales de disco y memoria, los servicios vigilados, los dominios de prueba, internos o externos, y si se espera acceso a Internet.
- **Protege la privacidad:** el informe no incluye nombres de equipo o usuario, direcciones IP o MAC, números de serie ni líneas de comandos.
- **Solo lee:** no repara nada, no envía el informe por su cuenta y no necesita permisos de administrador ni instalar dependencias.

Para ejecutarlo, desde la carpeta del repositorio:

```powershell
.\agent\Invoke-KerassAgent.ps1
```

También puede [darse de alta](docs/AGENTE-POWERSHELL.md#alta-en-el-servicio-central) en el servicio central con un código de un solo uso y guardar su credencial cifrada. Después, con otra orden, puede [enviar los informes](docs/AGENTE-POWERSHELL.md#envío-de-informes) que se hayan puesto en una cola local. Las dos cosas son opcionales y nunca ocurren solas. Hay una [ejecución automática](docs/AGENTE-POWERSHELL.md#ejecución-automática) preparada, con su instalador, que **todavía no está instalada ni probada en un equipo real**.

Sus 263 pruebas automáticas son correctas en PowerShell 5.1 y 7.6.6. El alta, el envío y la ejecución automática se han [probado en las dos versiones](docs/AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b) con informes ficticios y una API con una base desechable. El envío al servicio KERASS real está [validado en PowerShell 5.1](docs/AGENTE-POWERSHELL.md#validación-contra-el-kerass-real) con un informe ficticio. **En PowerShell 7 falta probarlo contra ese servicio.** El diagnóstico también se ha [validado en un laboratorio](docs/AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2) con Active Directory, donde detectó un fallo real del DNS interno y su recuperación. La [guía del agente](docs/AGENTE-POWERSHELL.md) explica cómo funciona, las pruebas realizadas y sus limitaciones.

## Funcionalidades futuras

Ninguna está completa. Del servidor central y de la integración con LEVIAIR ya existe una parte, que se indica en la [hoja de ruta](#hoja-de-ruta).

| Componente | Función prevista |
|---|---|
| **Ampliación del agente** | Ejecutarse y enviar los informes de forma programada: preparado, falta instalarlo y probarlo. |
| **Servidor central** | Recibir y procesar los informes, registrar equipos, comprobaciones, incidencias y diagnósticos, y ofrecer una API. |
| **Panel de monitorización** | Consultar el estado de los equipos, las alertas, los diagnósticos y el historial, y gestionar incidencias. |
| **Integración ITSM** | Generar tickets en LEVIAIR mediante una API, con un diseño desacoplado que permita conectar otras plataformas. |
| **Automatización controlada** | Proponer reparaciones de un catálogo previamente autorizado. |
| **Asistencia mediante IA** | Resumir diagnósticos y proponer soluciones. |

### Límites de seguridad previstos

- Las operaciones que puedan modificar equipos requerirán aprobación humana.
- Solo se podrán ejecutar acciones del catálogo autorizado, y se registrarán junto con sus resultados.
- La IA no podrá ejecutar reparaciones de forma autónoma.

## Hoja de ruta

| Fase | Contenido | Estado |
|---|---|---|
| 1 | Agente de diagnóstico local en PowerShell | Implementado; cerrada documentalmente |
| 2 | Laboratorio virtual con Windows Server, Active Directory y equipos cliente | Cerrada documentalmente: agente validado en Windows 10 con PowerShell 5.1 y 7.6.6. Windows 11, aplazado por requisitos de hardware |
| 3 | Integración con LEVIAIR mediante API para crear tickets, con un servicio central mínimo | Sin terminar. **3A, en progreso:** entregas 1 a 9, de 10, completadas. Entrega 1, el [esqueleto del servicio](docs/SERVIDOR.md). De la entrega 2, el [contrato](docs/CONTRATO.md) (2A), cerrado, y el [validador](docs/SERVIDOR.md#kerasscore-el-validador) (2B), completado y aprobado, y una ruta provisional que validaba sin guardar (2C), completada y aprobada. Su resistencia a entradas hostiles (2D), completada y aprobada. La [prueba con un único informe real](docs/SERVIDOR.md#informe-real-bloque-2e) (2E), completada. Entrega 3, [base de datos](docs/SERVIDOR.md#base-de-datos) con aislamiento entre organizaciones, completada y aprobada. De la entrega 4, identidad de los equipos, están cerrados el bloque 4A, [solo HTTPS](docs/SERVIDOR.md#https), y el 4B, [credenciales y administración](docs/SERVIDOR.md#herramienta-de-administración); el 4C, [alta y recepción guardada](docs/SERVIDOR.md#alta-de-un-equipo), está implementado, probado y aprobado; y el 4D, [alta desde el agente](docs/AGENTE-POWERSHELL.md#alta-en-el-servicio-central), validado en PowerShell 5.1 y 7.6.6 y cerrado. Entrega 5, recepción sin duplicados y [consulta de los informes](docs/SERVIDOR.md#consultar-el-estado-y-los-informes) con la herramienta, completada y comprobada en la base real con datos ficticios. Entrega 6, [fallos y límites](docs/SERVIDOR.md#fallos-y-límites-entrega-6), completada con bases desechables. Entrega 7, [controles de seguridad](docs/SERVIDOR.md#controles-de-seguridad-entrega-7) exigidos antes de recibir informes reales, completada con bases desechables; no autoriza esos informes. Entrega 8, [limpieza de datos antiguos, copias comprobadas y medición](docs/SERVIDOR.md#limpieza-copias-y-capacidad-entrega-8), completada con bases desechables; sus copias y la migración ya se han [aplicado al servicio real](docs/SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3), sin usar la limpieza. Entrega 9, [envío manual desde el agente](docs/AGENTE-POWERSHELL.md#envío-de-informes), completada y validada con informes ficticios en PowerShell 5.1, también contra el KERASS real, y, contra una API imitada, en la 7.6.6. De la entrega 10, implementados la [operación del servidor](docs/SERVIDOR.md#operación) (10A) y la [ejecución automática del agente](docs/AGENTE-POWERSHELL.md#ejecución-automática) (10B), y [activado el servidor](docs/SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3) (10C, fases 1 a 3); la tarea de mantenimiento está instalada, sin limpieza; faltan el agente y el laboratorio. **3B (LEVIAIR), en progreso:** [incidencias](docs/SERVIDOR.md#incidencias) y [tickets](docs/SERVIDOR.md#tickets) (3B.1), aprobados, y su [prueba con una copia aislada de LEVIAIR](docs/PRUEBA-LEVIAIR.md) (3B.2), aprobada. La [conexión con el real](docs/INTEGRACION-LEVIAIR.md) (3B.3) se probó con un único ticket ficticio y está desconectada y en pausa |
| 4 | Reparaciones controladas con autorización humana | Sin empezar |
| 5 | Inteligencia artificial para diagnóstico y sugerencias | Sin empezar |

El diseño y la arquitectura son trabajo preparatorio. La fase 3 se organiza en dos bloques, el servicio central (3A) y la integración con LEVIAIR (3B), y no estará terminada hasta completar ambos. El servicio usará ASP.NET Core con .NET 10, PostgreSQL 18 y Docker Compose. El panel de monitorización forma parte de la visión, pero no tiene fase asignada.

## Documentación

- [Visión del proyecto](docs/VISION.md): referencia funcional completa.
- [Guía del agente](docs/AGENTE-POWERSHELL.md): uso, pruebas y limitaciones de lo implementado.
- [Arquitectura](docs/architecture/OVERVIEW.md): diseño previsto del sistema completo.
- [Servicio central](docs/SERVIDOR.md): cómo ejecutar y entender lo que existe hoy.
- [Prueba con una copia de LEVIAIR](docs/PRUEBA-LEVIAIR.md): cómo se ha validado la integración y sus resultados.
- [Conexión con LEVIAIR](docs/INTEGRACION-LEVIAIR.md): proxy, pausas, seguridad, recuperación y resultados. Probada con un ticket ficticio y desconectada.
- [Contrato del informe](docs/CONTRATO.md): formato exacto, campos opcionales, ejemplos y descripción OpenAPI de la API.
- [Fase 3](docs/architecture/PHASE-3.md): propuesta de diseño y entregas del servicio central.
- [Decisiones](docs/architecture/DECISIONS.md): qué está aprobado, recomendado o pendiente.
