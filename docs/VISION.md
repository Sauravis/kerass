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

El proyecto se desarrollará por fases:

1. Diseño y arquitectura.
2. Agente de diagnóstico PowerShell.
3. Servicio central y recepción de informes.
4. Panel de monitorización.
5. Integración con LEVIAIR.
6. Acciones de reparación controladas.
7. Asistencia mediante IA.
8. Pruebas, seguridad y documentación.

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

KERASS está en fase de planificación inicial. Todavía no debe implementarse ninguna funcionalidad de aplicación.
