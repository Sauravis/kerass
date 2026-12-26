# KERASS: visión del proyecto

Este documento es la referencia funcional de KERASS durante su desarrollo. Describe lo que se quiere construir, no lo que ya existe. El estado actual se indica en [Situación actual](#5-situación-actual).

KERASS será una plataforma de monitorización, diagnóstico y automatización de incidencias informáticas orientada a entornos empresariales.

Su objetivo es ayudar a los departamentos IT a detectar problemas en los equipos informáticos, identificar posibles causas, generar incidencias automáticamente y facilitar su resolución mediante acciones controladas.

No se busca desarrollar simplemente otra aplicación de gestión, sino una solución que combine administración de sistemas, redes, automatización, desarrollo de software, seguridad e inteligencia artificial.

## 1. Funcionamiento general

### Agentes de diagnóstico

- Se ejecutarán inicialmente en equipos Windows.
- Recopilarán información sobre hardware, almacenamiento, memoria, CPU y servicios.
- Comprobarán conectividad, DNS y otros aspectos de red.
- Detectarán anomalías mediante reglas de diagnóstico.
- Enviarán informes al servicio central.

### Servidor central

- Recibirá y procesará los informes.
- Registrará equipos, comprobaciones, incidencias y diagnósticos.
- Gestionará la comunicación con los agentes.
- Proporcionará una API para los diferentes componentes.

### Panel de monitorización

- Mostrará los equipos registrados.
- Permitirá consultar su estado.
- Mostrará alertas, diagnósticos e historial.
- Permitirá gestionar las incidencias detectadas.

### Integración ITSM

- KERASS podrá integrarse con LEVIAIR mediante una API.
- Cuando detecte un problema relevante, podrá generar automáticamente un ticket.
- La integración será desacoplada para permitir conectar otras plataformas en el futuro.

### Automatización controlada

- Permitirá proponer acciones de reparación.
- Las acciones estarán limitadas a un catálogo previamente autorizado.
- Las operaciones que puedan modificar equipos requerirán aprobación humana.
- Se registrarán las acciones y sus resultados.

### Inteligencia artificial

- Podrá analizar diagnósticos y resumir problemas.
- Propondrá posibles soluciones.
- No tendrá capacidad autónoma para ejecutar reparaciones.
- Las recomendaciones deberán basarse en información disponible y acciones permitidas.

## 2. Objetivos de aprendizaje

KERASS también será un proyecto práctico para desarrollar conocimientos en:

- PowerShell y administración de Windows.
- Sistemas Windows Server y Linux.
- Redes TCP/IP, DNS y DHCP.
- APIs REST y arquitectura backend.
- Bases de datos.
- Docker y despliegue de servicios.
- Monitorización e inventario.
- Seguridad, autenticación, permisos y auditoría.
- Automatización IT.
- Inteligencia artificial aplicada al diagnóstico.

## 3. Desarrollo progresivo

El proyecto se desarrollará en cinco fases:

1. Agente de diagnóstico local en PowerShell.
2. Laboratorio virtual con Windows Server, Active Directory y equipos cliente.
3. Integración con LEVIAIR mediante API para crear tickets.
4. Reparaciones controladas con autorización humana.
5. Incorporación de inteligencia artificial para diagnóstico y sugerencias.

El diseño y la arquitectura son trabajo preparatorio, no una fase. Las pruebas, la seguridad y la documentación forman parte de todas las fases.

La fase 3 se organiza internamente en dos bloques: 3A, un servicio central mínimo que recibe, valida y guarda los informes; y 3B, la integración con LEVIAIR. Son una forma de ordenar el trabajo, no fases nuevas: la fase 3 no estará terminada hasta completar la integración con LEVIAIR. Su [propuesta de diseño](architecture/PHASE-3.md) se divide en entregas pequeñas. El panel de monitorización, descrito en el apartado 1, no tiene todavía una fase asignada. Las decisiones están en [DECISIONS.md](architecture/DECISIONS.md).

Cada fase deberá producir funcionalidades reales, verificables y documentadas.

## 4. Criterios fundamentales

- Priorizar funcionalidad real frente a complejidad innecesaria.
- Diseñar una arquitectura mantenible y ampliable.
- No implementar funcionalidades antes de definirlas.
- No presentar funcionalidades planificadas como terminadas.
- Priorizar la seguridad desde el diseño.
- Documentar las decisiones técnicas importantes.
- Mantener pruebas para las funcionalidades implementadas.
- Evitar dependencias innecesarias y sobreingeniería.

## 5. Situación actual

| Estado | Qué incluye |
|---|---|
| Fase 1, cerrada documentalmente | Agente de diagnóstico local en PowerShell |
| Fase 2, cerrada documentalmente | Laboratorio con Windows Server, Active Directory y un cliente Windows 10. Agente [validado allí](AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2) con PowerShell 5.1 y 7.6.6 |
| Pendiente | Validar el agente en Windows 11, aplazado hasta disponer de hardware compatible, y probar [otras averías reales](AGENTE-POWERSHELL.md#qué-está-validado-simulado-y-pendiente) |
| Fase 3, sin terminar | **3A, en progreso:** entrega 1 completada, el [esqueleto del servicio central](SERVIDOR.md). De la entrega 2 están hechos el [contrato del informe](CONTRATO.md) (bloque 2A) y el [validador](SERVIDOR.md#kerasscore-el-validador) (bloque 2B) y una ruta provisional que validaba informes ficticios sin guardarlos (bloque 2C); su resistencia a entradas hostiles (bloque 2D); y la [prueba con un único informe real](SERVIDOR.md#informe-real-bloque-2e) (bloque 2E), los cinco completados. La entrega 3, la [base de datos](SERVIDOR.md#base-de-datos) con aislamiento, está completada y aprobada. De la entrega 4 están cerrados los bloques 4A, [solo HTTPS](SERVIDOR.md#https), y 4B, [credenciales y administración](SERVIDOR.md#herramienta-de-administración); el 4C, [alta y recepción guardada](SERVIDOR.md#alta-de-un-equipo), está implementado, probado con datos ficticios y aprobado; y el 4D, el [alta desde el agente](AGENTE-POWERSHELL.md#alta-en-el-servicio-central), validado en PowerShell 5.1 y 7.6.6 y cerrado. La entrega 5, con la [consulta del estado y de los informes](SERVIDOR.md#consultar-el-estado-y-los-informes), está completada y comprobada en la base real con datos ficticios. La entrega 6, [fallos y límites](SERVIDOR.md#fallos-y-límites-entrega-6), está completada, con caídas provocadas en bases desechables. La entrega 7, los [controles de seguridad](SERVIDOR.md#controles-de-seguridad-entrega-7) exigidos antes de recibir informes reales, está completada, sin que eso los autorice. La entrega 8, [limpieza, copias y capacidad](SERVIDOR.md#limpieza-copias-y-capacidad-entrega-8), está completada con bases desechables. Las copias, programadas, y la migración están ya en el entorno real; la limpieza no se ha usado en él. La entrega 9, el [envío manual de informes](AGENTE-POWERSHELL.md#envío-de-informes) desde el agente, está completada y validada con informes ficticios en PowerShell 5.1, también contra el KERASS real, y, contra una API imitada, en la 7.6.6; los reales siguen sin autorizarse. De la entrega 10 están implementados los bloques 10A, [operación del servidor](SERVIDOR.md#operación), y 10B, [ejecución automática del agente](AGENTE-POWERSHELL.md#ejecución-automática), probados en [PowerShell 5.1 y 7.6.6](AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b); su [activación y vuelta atrás](SERVIDOR.md#activar-0006-y-volver-atrás) están ensayadas en bases desechables, y el servidor real está [activado](SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3) desde el bloque 10C (fases 1 a 3); la tarea de mantenimiento está instalada, sin limpieza; faltan el agente y el laboratorio. **3B, en progreso:** [incidencias](SERVIDOR.md#incidencias) y [tickets](SERVIDOR.md#tickets) (3B.1), aprobados; y su [prueba con una copia aislada de LEVIAIR](PRUEBA-LEVIAIR.md) (3B.2), aprobada. De la [conexión con el LEVIAIR real](INTEGRACION-LEVIAIR.md) (3B.3) se han completado y aprobado las cinco entregas, con un único ticket ficticio; está desconectada y en pausa |
| Futuro, sin empezar | Fases 4 y 5, y panel de monitorización |

La [guía del agente](AGENTE-POWERSHELL.md) y la [guía del servicio](SERVIDOR.md) describen lo implementado. No se inicia una fase ni una entrega nueva sin autorización expresa.
