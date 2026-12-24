# Decisiones de arquitectura

Registro de decisiones de KERASS y referencia para resolver dudas: si otro documento dice algo distinto, prevalece este.

| Estado | Significado | Dónde |
|---|---|---|
| **Aprobada** | Decidida por el responsable del proyecto | Secciones 1 y 2 |
| **Recomendada** | Propuesta razonada, **todavía sin aprobar** | Sección 3 |
| **Pendiente** | Falta información o una elección | Sección 4 |

Los números no cambian nunca, aunque cambie el estado. Si una decisión se sustituye, se conserva y se enlaza la nueva. Que una decisión esté aprobada no significa que esté implementada. **Solo está implementada la primera versión del agente PowerShell (fase 1)**; el servidor, el panel, la integración con LEVIAIR, las reparaciones y la IA son diseño.

## 1. Decisiones aprobadas

### Fijadas por la visión o las instrucciones iniciales

| Decisión | Origen |
|---|---|
| Los agentes se dirigen inicialmente a Windows | [Visión](../VISION.md) |
| La fase 1 es un agente de diagnóstico en PowerShell | Visión |
| Las reparaciones se limitan a un catálogo autorizado | Visión |
| Toda reparación requiere autorización humana explícita | Visión e instrucciones de diseño |
| La IA no ejecuta reparaciones | Visión |
| La integración ITSM es desacoplada | Visión |
| El entorno inicial es local, sin depender de Proxmox ni de un Home Lab | Instrucciones de diseño |

### D-23. Hoja de ruta de cinco fases

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** el proyecto tiene cinco fases, en este orden:
  1. Agente de diagnóstico local en PowerShell.
  2. Laboratorio virtual con Windows Server, Active Directory y equipos cliente.
  3. Integración con LEVIAIR mediante API para crear tickets.
  4. Reparaciones controladas con autorización humana.
  5. Inteligencia artificial para diagnóstico y sugerencias.
- **Trabajo preparatorio:** el diseño y la arquitectura no son una fase.
- **Consecuencia:** el servidor central y el panel siguen en la visión, pero sin fase asignada en ese momento. D-29 orienta después un servicio central mínimo hacia la fase 3; el panel sigue sin fase.

### D-03. Agente en dos etapas

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** PowerShell para recopilar y diagnosticar (desde la fase 1); C#/.NET para la ejecución controlada (fase 4).
- **Por qué:** PowerShell da acceso inmediato a los datos de Windows y es ideal para aprender administración. Un componente con privilegios necesita más garantías: servicio nativo, tipos estrictos y binarios firmados.
- **Alternativas descartadas:** PowerShell para siempre; C# desde el inicio, que retrasaría el aprendizaje de Windows; Go y Python, por peor encaje.
- **Consecuencia:** los recopiladores se reescribirán. Se conservan el contrato, las reglas y los casos de prueba.

### D-04. Compatibilidad con PowerShell 5.1 y 7

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** un único código que funcione en ambas versiones, con pruebas de compatibilidad en las dos.
- **Por qué:** la 5.1 es la que traen los Windows actuales, pero está en desuso; la 7 es su sustituta.
- **Alternativas descartadas:** solo 5.1, por no tener futuro; solo 7, porque obligaría a instalarla en cada equipo.
- **Consecuencia:** no se puede usar la sintaxis exclusiva de la 7, y las pruebas deben ejecutarse en las dos. El agente se ha [ejecutado en el laboratorio](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2) con la 5.1 y la 7.6.6. Las [pruebas automáticas](../AGENTE-POWERSHELL.md#pruebas-automáticas-finales-de-la-fase-2) se han ejecutado en ambas, sin fallos.

### D-17. Sistemas operativos

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** Windows 11 es la plataforma principal. Windows 10 22H2 es compatibilidad **heredada y limitada**, y no se recomienda.
- **Por qué:** Windows 10 dejó de tener soporte general el 14 de octubre de 2025; solo recibe actualizaciones de seguridad extendidas quien se acoge a ese programa.
- **Qué significa «limitada»** (concreción recomendada): solo cubre el agente PowerShell; los fallos exclusivos de Windows 10 no bloquean el avance, y no se promete el agente .NET ni las reparaciones.
- **Consecuencia:** el equipo de desarrollo actual usa Windows 10, así que no basta para validar la plataforma principal. Esa validación está aplazada (D-32).

### D-18. Alcance de la primera versión del agente

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** CPU, RAM, disco, servicios, conectividad y DNS.
- **Fuera de esta versión:** eventos, actualizaciones, Defender, reinicio pendiente, SMART detallado, BitLocker y temperaturas.
- **Por qué:** es un conjunto pequeño, útil y legible sin privilegios de administrador en la prueba realizada.
- **Consecuencia:** lo que queda fuera no aparece en el informe, ni siquiera como «no permitido».

### D-19. Privacidad

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** se excluyen nombres de usuario, líneas de comandos y contenido completo de los eventos de Windows. Solo se recopilan los metadatos necesarios para el diagnóstico.
- **Por qué:** el dato que no se recoge no se puede filtrar ni usar mal.
- **Alternativa descartada:** recopilar todo y filtrar en el servidor, porque el dato ya habría salido del equipo.
- **Consecuencia:** algunos diagnósticos exigirán que un técnico mire el equipo. La lista concreta está en [AGENT.md](AGENT.md#7-privacidad).

### D-24. Avisos de RAM con una sola medición

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** mantener el comportamiento actual: aviso con menos del 10 % de memoria disponible y crítico con menos del 5 %.
- **Diseño anterior:** sin avisos hasta tener historial en el servidor.
- **Por qué:** es útil desde el primer día y no necesita servidor.
- **Consecuencia aceptada:** un pico temporal puede producir algún aviso.

### D-25. Conectividad según Windows

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** mantener la comprobación nativa de Windows, sin pruebas HTTPS externas por ahora.
- **Diseño anterior:** una petición HTTPS propia a un destino configurado.
- **Por qué:** evita contactar con sitios externos.
- **Consecuencia:** el resultado depende del criterio de Windows, que puede equivocarse con algunos proxies o cortafuegos.

### D-26. Campo `overall_status`

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** forma parte del formato actual del informe, con los valores `ok`, `warning` y `critical`.
- **Diseño anterior:** el contrato no lo incluía.
- **Por qué:** resume el estado sin tener que interpretar todo el informe.
- **Consecuencia:** el futuro agente C# también deberá generarlo.

### D-27. JSON Schema en la fase 3

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** crear el esquema común en la fase 3, **antes** de desarrollar la integración entre el agente y el servidor.
- **Diseño anterior:** el esquema existía desde el principio.
- **Por qué:** hasta entonces ningún otro programa lee los informes.
- **Consecuencia:** mientras tanto, el formato se comprueba con las pruebas del agente y tres ejemplos.

### D-28. Validación en Windows 11 y PowerShell 7 durante la fase 2

*Aprobada el 23 de diciembre de 2026. Sustituida en lo relativo a Windows 11 por [D-32](#d-32-validación-en-windows-11-aplazada).*

- **Decisión:** validar el agente en esos entornos con el laboratorio virtual de la fase 2.
- **Alternativa descartada:** hacerlo antes de cerrar la fase 1, con GitHub Actions y un Windows 11 real o virtual. Era la recomendación anterior.
- **Consecuencia:** Windows 11 es la plataforma principal (D-17), pero **el agente todavía no está validado en ella**. No debe afirmarse lo contrario hasta tener resultados.
- **Resultado en PowerShell 7:** el agente se ha ejecutado correctamente en la 7.6.6, sobre Windows 10 Enterprise Evaluation 22H2 ([resultados](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2)). Las [pruebas automáticas](../AGENTE-POWERSHELL.md#pruebas-automáticas-finales-de-la-fase-2) dan allí 124 correctas, 1 omitida y 0 fallidas.

### D-29. Servicio central mínimo en la fase 3

*Aceptada como orientación el 23 de diciembre de 2026.*

- **Orientación:** la fase 3 incluirá un servicio central mínimo para recibir informes y gestionar la integración con LEVIAIR.
- **Alternativa descartada:** que cada agente llame a LEVIAIR, porque obligaría a guardar una credencial en cada equipo y complicaría evitar tickets duplicados.
- **Alcance de la aceptación:** no aprueba tecnologías ni una arquitectura concreta. El diseño detallado se estudiará al llegar a la fase 3.
- **Consecuencia:** el diseño de servidor de estos documentos es material preparatorio y puede cambiar.

### D-30. Cierre documental de la fase 1

*Aprobada el 23 de diciembre de 2026.*

- **Decisión:** la fase 1 se cierra documentalmente. El agente está implementado y probado, con 79 de 79 pruebas automáticas superadas y pruebas funcionales satisfactorias.
- **Entorno de validación:** un único equipo con Windows 10 Pro 22H2 (compilación 19045) y PowerShell 5.1.19041.6456, edición Desktop.
- **Limitación de compatibilidad pendiente:** la validación en Windows 11 y PowerShell 7, que pasa a la fase 2 (D-28).
- **Qué no significa:** no autoriza a iniciar la fase 2 ni indica que el agente esté listo para uso en producción.

### D-31. DNS interno, DNS externo y redes aisladas

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** la configuración indica si cada nombre DNS es interno o externo (`scope`) y si se espera acceso a Internet (`external_access`). Se añaden los hallazgos `dns.internal_failed` (crítico) y `dns.external_failed` (aviso).
- **Por qué:** en una red aislada a propósito, el agente daba un crítico por no resolver nombres de Internet aunque el DNS interno funcionara. Además, un fallo solo interno quedaba en aviso.
- **Alternativas descartadas:** deducir el aislamiento de las mediciones, porque una avería se ve igual; y rechazar nombres externos en redes aisladas, porque se quiere poder conservarlos.
- **Consecuencia:** los campos del informe no cambian y las configuraciones anteriores dan el mismo resultado. El informe no indica si el aislamiento estaba declarado; se revisará en la fase 3.
- **Validación:** comprobada en el laboratorio con un fallo real del DNS interno y su recuperación ([resultados](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2)).

### D-32. Validación en Windows 11 aplazada

*Aprobada el 24 de diciembre de 2026. Sustituye a D-28 en lo relativo a Windows 11.*

- **Decisión:** aplazar la validación en Windows 11 hasta disponer de hardware oficialmente compatible con sus requisitos. No se eludirán las comprobaciones de compatibilidad.
- **Por qué:** el procesador del equipo que aloja el laboratorio no cumple el requisito oficial. Una instalación forzada no representaría un entorno admitido.
- **Alternativa utilizada:** un cliente con Windows 10 Enterprise Evaluation 22H2, plataforma heredada y limitada (D-17).
- **Consecuencia:** Windows 11 sigue siendo la plataforma principal, pero **el agente no está validado en ella**. Los resultados del laboratorio solo valen para Windows 10.

### D-33. Cierre documental de la fase 2

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** la fase 2 se cierra documentalmente, limitada a lo que se ha validado: el laboratorio con Windows Server, Active Directory y un cliente Windows 10, y el agente en PowerShell 5.1 y 7.6.6.
- **Resultados:** 125 pruebas correctas en PowerShell 5.1; 124 correctas y 1 omitida en la 7.6.6; ninguna fallida. En el laboratorio se detectaron un fallo real del DNS interno y su recuperación ([detalle](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2)).
- **Limitaciones pendientes:** la validación en Windows 11 (D-32), repetir el fallo del DNS en PowerShell 5.1 y probar otras averías reales, que [solo se han simulado o no se han probado](../AGENTE-POWERSHELL.md#qué-está-validado-simulado-y-pendiente).
- **Qué no significa:** no autoriza a iniciar la fase 3 ni indica que el agente esté validado en Windows 11 o listo para uso en producción.

## 2. Requisitos técnicos aprobados

El **qué** está aprobado; el **cómo** es una recomendación que puede ajustarse.

| Requisito | Qué se exige | Cómo se recomienda hacerlo |
|---|---|---|
| **R-1** | Contrato JSON versionado y común para PowerShell y C# | D-08 y [contrato](OVERVIEW.md#contrato-de-datos) |
| **R-2** | Identificación estable del equipo sin datos personales | D-20 e [identidad](SECURITY.md#identificación-del-equipo) |
| **R-3** | Reintentos progresivos sin conexión | D-21 y [reintentos](AGENT.md#reintentos) |
| **R-4** | Protección frente a informes duplicados | D-22 y [duplicados](OVERVIEW.md#protección-frente-a-duplicados) |
| **R-5** | Gestión segura de errores y recuperación | D-21 y [recuperación](AGENT.md#recuperación) |
| **R-6** | No ejecutar comandos arbitrarios recibidos del servidor | [Reglas](SECURITY.md#sin-comandos-arbitrarios) |
| **R-7** | Reparaciones limitadas por equipo, acción, caducidad y aprobación explícita | D-10 y [órdenes](SECURITY.md#7-órdenes-de-reparación-fase-4) |

## 3. Recomendaciones sin aprobar

### Pendientes de validación definitiva

#### D-06. ASP.NET Core con .NET 10 LTS

- **Recomendación:** backend en C#.
- **Alternativas:** FastAPI, más rápida para empezar pero sin compartir lenguaje con el agente; Slim, conocida pero con más piezas que construir; NestJS, con menor relación con Windows.
- **Consecuencia:** mayor curva de aprendizaje y necesidad del SDK de .NET.
- **Para validarla:** confirmar los sistemas admitidos, elegir SDK local o en contenedor y comprobar el consumo de memoria.

#### D-07. PostgreSQL 18 para datos y cola

- **Recomendación:** una sola base de datos con JSONB, particiones, RLS y cola de trabajos.
- **Alternativas:** MySQL, sin RLS nativo; SQLite, con concurrencia limitada; TimescaleDB, InfluxDB, Redis y RabbitMQ, sin necesidad demostrada.
- **Consecuencia:** hay que gestionar particiones y retención.
- **Para validarla:** probar con datos simulados la carga estimada, el aislamiento entre organizaciones y la detección de duplicados.

Aprobar C# para el agente de la fase 4 (D-03) **no** aprueba .NET 10 ni el backend en C#: son decisiones distintas.

### Resto de recomendaciones

#### D-01. Monolito modular

- **Recomendación:** una base de código con módulos separados y dos procesos, API y worker.
- **Alternativas:** microservicios, por complejidad operativa sin beneficio a esta escala; monolito sin módulos, porque dificulta crecer.
- **Consecuencia:** hay que vigilar los límites entre módulos, ya que nada físico los impone.

#### D-02. El agente inicia siempre la comunicación

- **Recomendación:** HTTPS saliente, informes cada 5 minutos y consulta de órdenes cada 60 segundos en la fase 4.
- **Alternativas:** WinRM o SSH desde el servidor, que exigen puertos y credenciales potentes; WebSocket, gRPC permanente y MQTT, más complejos.
- **Consecuencia:** las órdenes pueden tardar hasta un minuto.

#### D-05. Agente sin privilegios de administrador

- **Recomendación:** `LocalService` para la tarea programada y cuenta virtual para el servicio.
- **Alternativa:** ejecutar todo como `LocalSystem`; cualquier fallo daría control total del equipo.
- **Consecuencia:** hay datos inaccesibles, todos fuera de la primera versión.

#### D-08. Diseño del contrato JSON

- **Recomendación:** JSON con versión `mayor.menor`, esquema único en `contracts/` y los mismos ejemplos de prueba para los dos agentes.
- **Alternativas:** Protobuf, menos legible para aprender y depurar; formato libre, imposible de validar.
- **Consecuencia:** el servidor debe seguir aceptando la versión anterior mientras haya agentes sin actualizar.

#### D-09. Reglas deterministas repartidas

- **Recomendación:** el agente evalúa lo que cabe en un informe; el servidor, lo que requiere historial o varios equipos. Solo el servidor abre incidencias.
- **Alternativas:** todo en el agente, que no puede detectar su propia ausencia; todo en el servidor, que se aparta de la visión; aprendizaje automático, sin datos y difícil de explicar.
- **Consecuencia:** cada regla tiene un único lugar de evaluación documentado.

#### D-10. Órdenes firmadas y ejecutor separado

- **Recomendación:** para cumplir R-7, órdenes firmadas que verifica un ejecutor local con catálogo cerrado.
- **Alternativas:** scripts remotos, incompatibles con R-6; añadir privilegios al agente.
- **Consecuencia:** más trabajo en la fase 4 y ninguna reparación desatendida.

#### D-11. Credencial por agente y evolución a mTLS

- **Recomendación:** secreto individual al crear el servicio central (fase 3) y certificados antes de la fase 4 o de un uso real.
- **Alternativas:** clave compartida, que compromete todo si se filtra; mTLS desde el primer día, que añade gestión de certificados antes de tener algo que proteger.
- **Consecuencia:** habrá que migrar las credenciales existentes.

#### D-12. Organizaciones separadas desde el modelo inicial

- **Recomendación:** `organization_id` en todos los datos, con filtro en la aplicación y RLS. La interfaz gestionaría una sola organización al principio.
- **Alternativas:** añadirlo más tarde, con una migración arriesgada; una base por organización, más costosa de operar.
- **Consecuencia:** algo más de trabajo en cada tabla y prueba.

#### D-13. Puerto ITSM con bandeja de salida

- **Recomendación:** interfaz propia, adaptadores por plataforma y uno simulado para desarrollar.
- **Alternativas:** llamar a LEVIAIR desde el módulo de incidencias o compartir su base de datos; ambas acoplan los productos.
- **Consecuencia:** el ticket se crea poco después que la incidencia, no en el mismo instante.

#### D-14. Panel en React y TypeScript

- **Recomendación:** aplicación web en el mismo origen que la API.
- **Alternativas:** Blazor, que suma otro modelo nuevo; Grafana, que no cubre incidencias ni aprobaciones.
- **Consecuencia:** el proyecto usaría dos lenguajes principales además de PowerShell.

#### D-15. Docker Compose en local y agente en Windows

- **Recomendación:** servidor en contenedores con memoria limitada y agente ejecutado directamente.
- **Alternativas:** Kubernetes, por consumo y complejidad; alojar el servidor en máquinas virtuales permanentes, por espacio. El laboratorio de la fase 2 es independiente de esta elección.
- **Consecuencia:** algunas pruebas necesitarán Windows Sandbox o una máquina virtual temporal.

#### D-16. Actualizaciones manuales al principio

- **Recomendación:** sin actualización automática hasta tener un diseño de seguridad propio.
- **Alternativa:** descarga y ejecución automáticas desde el servidor, que equivale a ejecución remota de código y choca con R-6.
- **Consecuencia:** no es práctico para muchos equipos, algo aceptable en el laboratorio.

#### D-20. Identificadores aleatorios

- **Recomendación:** `installation_id` generado al azar en el equipo y `device_id` asignado por el servidor en el alta. Ninguno se calcula a partir de datos del equipo.
- **Alternativas:** nombre del equipo, que cambia y a menudo contiene el nombre de una persona; dirección MAC, número de serie o SID, que permiten rastrear el equipo fuera de KERASS; `MachineGuid`, que puede repetirse en equipos clonados.
- **Consecuencia:** tras reinstalar, un administrador debe vincular el equipo con su ficha anterior para conservar el historial.

#### D-21. Cola local, reintentos y recuperación

- **Recomendación:** esperas de 5, 10, 20 y 30 minutos como máximo; estado guardado en disco; escritura en archivo temporal y posterior cambio de nombre.
- **Alternativas:** reintentar sin pausa, que satura al servidor cuando vuelve; reintentar solo en memoria, que pierde datos al reiniciar.
- **Consecuencia:** el servidor puede recibir informes antiguos y debe tratarlos por la hora de medición.

#### D-22. Registro de recepción contra duplicados

- **Recomendación:** tabla pequeña **sin particionar** con clave única de equipo e informe, más un procesamiento repetible sin efectos adicionales.
- **Alternativa:** clave única en la tabla de informes. En PostgreSQL, si está particionada por fecha, la clave debe incluir la fecha y no impediría un duplicado recibido otro día.
- **Consecuencia:** una escritura más por informe y una limpieza periódica.

## 4. Cuestiones pendientes

### Diferencias entre el diseño y la implementación

Resueltas. Se conserva el resumen como historial:

| Tema | Diseño original | Implementación actual (0.1.0) | Resolución |
|---|---|---|---|
| Avisos de RAM | Sin avisos hasta tener historial | Avisa con una sola medición | Se mantiene (D-24) |
| Conectividad | Prueba HTTPS propia | Comprobación nativa de Windows | Se mantiene (D-25) |
| `overall_status` | No figuraba en el contrato | Incluido en el informe | Se incorpora al formato (D-26) |
| JSON Schema común | Un único esquema | No existe | Se creará en la fase 3 (D-27) |

### Panel y alcance del servicio central

El panel de monitorización no tiene fase asignada. Del servicio central solo está aceptada la orientación de D-29; queda por decidir qué partes del diseño de servidor entran en la fase 3.

### Para fases posteriores

| Cuestión | Antes de |
|---|---|
| Repetir el fallo real del DNS en PowerShell 5.1 y probar otras averías reales (D-33) | Sin fecha |
| Validar el agente en Windows 11 (D-32) | Sin fecha; requiere hardware compatible |
| Diseño detallado del servicio central mínimo (D-29) | Fase 3 |
| Crear el JSON Schema (D-27) | Integración entre agente y servidor, en la fase 3 |
| Asignar fase al panel | Sin fecha |
| Verificar la API de LEVIAIR ([lista](OVERVIEW.md#leviair-pendiente-de-verificar)) | Fase 3 |
| Validar .NET 10 para el backend (D-06) y PostgreSQL 18 (D-07) | Fase 3 |
| Aprobar el resto de recomendaciones del servidor (D-01, D-02, D-09, D-11, D-12, D-15) | Fase 3 |
| Instalar el SDK de .NET o usarlo en contenedor | Fase 3 |
| Retención de incidencias y auditoría | Fase 3 |
| Aprobar el panel en React (D-14) | Panel |
| Versión de .NET del agente y si admite Windows 10 22H2 | Fase 4 |
| Primeras acciones del catálogo y su nivel de riesgo | Fase 4 |
| Firma con clave propia de cada aprobador | Fase 4 |
| Firma de código y su coste | Distribuir a terceros |
| IA local o en la nube, y qué datos puede recibir | Fase 5 |
| Fecha para retirar Windows 10 | Octubre de 2027 |
| Licencia del repositorio público | Aceptar uso o contribuciones externas |

## 5. Riesgos del proyecto

| Riesgo | Respuesta |
|---|---|
| Alcance excesivo para una persona | Cada fase debe ser útil por sí sola |
| Demasiadas tecnologías nuevas a la vez | Fase 1 solo con PowerShell; el servicio central se abordará en la fase 3 |
| Desarrollar en Windows 10 y dar por bueno Windows 11 | Validarlo cuando haya hardware compatible e indicarlo como pendiente hasta entonces (D-32) |
| Demasiados avisos falsos | Pocas reglas al inicio, persistencia y ajuste con datos reales |
| Que el sistema sea una puerta de entrada | Solo lectura hasta la fase 4 y barreras independientes |
| Que los dos agentes interpreten distinto el contrato | Mismo esquema y mismos ejemplos de prueba para ambos |
