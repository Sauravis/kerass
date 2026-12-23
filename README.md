# KERASS

Plataforma de monitorización, diagnóstico y automatización de incidencias IT orientada a entornos empresariales.

> **Estado: planificación inicial.** Este repositorio todavía no contiene código de aplicación. Todo lo descrito a continuación son objetivos y funcionalidades futuras.

## Qué es KERASS

KERASS se plantea como una ayuda para los departamentos IT: detectar problemas en los equipos informáticos, identificar sus posibles causas, generar incidencias automáticamente y facilitar su resolución mediante acciones controladas.

El proyecto combina administración de sistemas, redes, automatización, desarrollo de software, seguridad e inteligencia artificial. También es un proyecto práctico de aprendizaje en esas áreas.

## Objetivos

- Detectar problemas en los equipos y facilitar la identificación de su causa.
- Generar incidencias automáticamente cuando se detecte un problema relevante.
- Facilitar la reparación mediante acciones autorizadas, con aprobación humana y registro de resultados.
- Integrarse con plataformas ITSM sin depender de una en concreto.
- Mantener una arquitectura segura, ampliable y sin complejidad innecesaria.

## Funcionalidades futuras

Ninguna de estas funcionalidades está implementada.

| Componente | Función prevista |
|---|---|
| **Agentes de diagnóstico** | Recopilar información de equipos Windows (hardware, almacenamiento, memoria, CPU, servicios y red), detectar anomalías mediante reglas y enviar informes. |
| **Servidor central** | Recibir y procesar los informes, registrar equipos, comprobaciones, incidencias y diagnósticos, y ofrecer una API. |
| **Panel de monitorización** | Consultar el estado de los equipos, las alertas, los diagnósticos y el historial, y gestionar incidencias. |
| **Integración ITSM** | Generar tickets en LEVIAIR mediante una API, con un diseño desacoplado que permita conectar otras plataformas. |
| **Automatización controlada** | Proponer reparaciones de un catálogo previamente autorizado. |
| **Asistencia mediante IA** | Resumir diagnósticos y proponer soluciones. |

### Límites de seguridad previstos

- Las operaciones que puedan modificar equipos requerirán aprobación humana.
- Solo se podrán ejecutar acciones del catálogo autorizado, y se registrarán junto con sus resultados.
- La IA no podrá ejecutar reparaciones de forma autónoma.

## Fases de desarrollo

1. Diseño y arquitectura.
2. Agente de diagnóstico PowerShell.
3. Servicio central y recepción de informes.
4. Panel de monitorización.
5. Integración con LEVIAIR.
6. Acciones de reparación controladas.
7. Asistencia mediante IA.
8. Pruebas, seguridad y documentación.

Todas las fases están pendientes. La arquitectura y las tecnologías se definirán en la primera.

## Documentación

- [Visión del proyecto](docs/VISION.md): referencia funcional completa.
