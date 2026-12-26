# Decisiones de arquitectura

Registro de decisiones de KERASS y referencia para resolver dudas: si otro documento dice algo distinto, prevalece este.

| Estado | Significado | Dónde |
|---|---|---|
| **Aprobada** | Decidida por el responsable del proyecto | Secciones 1 y 2 |
| **Recomendada** | Propuesta razonada, **todavía sin aprobar** | Sección 3 |
| **Pendiente** | Falta información o una elección | Sección 4 |

Los números no cambian nunca, aunque cambie el estado. Si una decisión se sustituye, se conserva y se enlaza la nueva. Que una decisión esté aprobada no significa que esté implementada. **Solo están implementados la primera versión del agente PowerShell (fase 1), el [esqueleto del servicio central](../SERVIDOR.md) (entrega 1 de la fase 3A), el [contrato JSON Schema](../CONTRATO.md) (bloque 2A), su [validador en C#](../SERVIDOR.md#kerasscore-el-validador) (bloque 2B), la [base de datos](../SERVIDOR.md#base-de-datos) (entrega 3), la [administración de equipos](../SERVIDOR.md#herramienta-de-administración) (bloque 4B) y el [alta y la recepción guardada](../SERVIDOR.md#alta-de-un-equipo) (bloque 4C) y las [incidencias](../SERVIDOR.md#incidencias) con envío de tickets (bloque 3B.1) y su [conexión con LEVIAIR](../INTEGRACION-LEVIAIR.md) (bloque 3B.3), probada con un único ticket ficticio y en pausa, y el [alta desde el agente](../AGENTE-POWERSHELL.md#alta-en-el-servicio-central) (bloque 4D)**. El resto del servidor, el panel, las reparaciones y la IA son diseño.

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
- **Situación el 24 de diciembre de 2026:** esquema creado en el [bloque 2A](PHASE-3.md#entrega-2-contrato-y-validación) y explicado en [CONTRATO.md](../CONTRATO.md). Implementado y probado.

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
- **Actualización:** la organización de la fase 3 está en D-34, y sus tecnologías, en D-06, D-07 y D-15.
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

### D-34. Organización interna de la fase 3

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** la fase 3 se organiza en dos bloques: **3A**, servicio central; y **3B**, integración con LEVIAIR. El trabajo se divide en [entregas pequeñas](PHASE-3.md#12-entregas).
- **Qué no cambia:** siguen siendo las cinco fases de D-23, en el mismo orden. 3A y 3B son solo una forma de organizar el trabajo.
- **Condición:** la fase 3 **no se considerará terminada hasta completar la integración con LEVIAIR**.
- **Por qué:** la integración necesita antes un servicio que reciba los informes.
- **Alcance de la autorización:** cubre la planificación y la documentación. Cada entrega necesita su propia autorización.
- **Situación el 24 de diciembre de 2026:** 3A está en progreso, con la [entrega 1](../SERVIDOR.md#resultados) completada. De la entrega 2 están completados el bloque 2A, cerrado documentalmente, los bloques 2B, 2C y 2D, aprobados, y el 2E, completado. La entrega 3 está completada y aprobada (D-42). De la 4, cerrados los bloques 4A a 4C. De 3B, implementado el 3B.1 con un LEVIAIR simulado (D-46). Lo demás no está autorizado.

### D-01. Monolito modular

*Aprobada el 24 de diciembre de 2026, con condiciones.*

- **Decisión:** una sola base de código dividida en módulos, con una arquitectura sencilla.
- **Condición:** no se añaden workers, colas ni otros servicios hasta que exista una necesidad concreta. En el bloque 3A no hay worker.
- **Diseño anterior:** dos procesos, API y worker, desde el principio.
- **Alternativas descartadas:** microservicios, por complejidad operativa sin beneficio a esta escala; monolito sin módulos, porque dificulta crecer.
- **Consecuencia:** hay que vigilar los límites entre módulos, ya que nada físico los impone. Mientras no haya worker, la limpieza de datos antiguos se hace con un comando (D-54).

### D-06. ASP.NET Core con .NET 10 LTS

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** backend en C# con ASP.NET Core y .NET 10.
- **Por qué:** comparte lenguaje con el agente de la fase 4, incluye mucha seguridad ya resuelta y tiene soporte hasta noviembre de 2028.
- **Alternativas descartadas:** FastAPI, más rápida para empezar pero sin compartir lenguaje con el agente; Slim, conocida pero con más piezas que construir; NestJS, con menor relación con Windows.
- **Condición:** verificar la compatibilidad real **antes de implementar la entrega 1**. **Cumplida el 24 de diciembre de 2026** con una [prueba básica en marcha](PHASE-3.md#prueba-en-marcha-de-net-10-y-postgresql-18). Aquella prueba no incluía una API web, HTTPS, Entity Framework Core ni carga. La API web se comprobó después, en la [entrega 1](../SERVIDOR.md#resultados); lo demás sigue sin probar.
- **Consecuencia:** mayor curva de aprendizaje. No decide la versión de .NET del agente de la fase 4.

### D-07. PostgreSQL 18

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** PostgreSQL 18 como única base de datos del servicio.
- **Por qué:** reúne tablas relacionales, JSON y seguridad por filas, con soporte hasta noviembre de 2030.
- **Alternativas descartadas:** MySQL, sin seguridad por filas nativa; SQLite, con concurrencia limitada; TimescaleDB, InfluxDB, Redis y RabbitMQ, sin necesidad demostrada.
- **Condición:** la misma verificación previa a la entrega 1 que D-06, **cumplida** con la [misma prueba](PHASE-3.md#prueba-en-marcha-de-net-10-y-postgresql-18), que guardó y leyó un registro JSONB.
- **Qué no aprueba:** la cola de trabajos en la base de datos queda fuera por D-01. Las particiones siguen pendientes. La seguridad por filas y las primeras tablas se aprobaron después, en D-42.

### D-15. Docker Compose en local y agente en Windows

*Aprobada el 24 de diciembre de 2026, con condiciones.*

- **Decisión:** servidor en contenedores con memoria limitada y agente ejecutado directamente en Windows.
- **Condición:** el equipo tiene 16 GB de RAM. Durante el desarrollo no se mantienen encendidas máquinas virtuales que no se estén usando.
- **Alternativas descartadas:** Kubernetes, por consumo y complejidad; alojar el servidor en máquinas virtuales permanentes, por espacio. El laboratorio de la fase 2 es independiente de esta elección.
- **Consecuencia:** algunas pruebas necesitarán el laboratorio, Windows Sandbox o una máquina virtual temporal.
- **Situación:** en uso desde la [entrega 1](../SERVIDOR.md), solo con la API y sus pruebas.

### D-35. SDK de .NET en contenedor

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** compilar y probar el servidor dentro del contenedor oficial del SDK, sin instalar .NET en Windows.
- **Por qué:** la [lista oficial de sistemas de .NET 10](https://github.com/dotnet/core/blob/main/release-notes/10.0/supported-os.md) no incluye Windows 10 Pro 22H2, el sistema del equipo de desarrollo.
- **Alternativa descartada:** instalar el SDK en Windows. Podría funcionar, pero sin soporte.
- **Consecuencia:** comandos más largos y menos ayuda del editor.

### D-36. Descargas e instalaciones autorizadas por entrega

*Aprobada el 24 de diciembre de 2026.*

- **Decisión:** antes de cada entrega que necesite descargas o instalaciones se presenta una lista con cada componente, su procedencia, su finalidad y el espacio aproximado, y **se espera autorización**.
- **Por qué:** permite saber qué entra en el equipo y para qué.
- **Consecuencia:** más pausas. Un componente que no esté en la lista necesita una autorización nueva.

### D-37. Contrato 1.0 estricto y herramienta para probarlo

*Aprobada el 24 de diciembre de 2026, para el bloque 2A. Completada el mismo día con el criterio sobre campos desconocidos.*

- **Decisión:** el esquema acepta exclusivamente la versión 1.0 y describe lo que el agente hace hoy, sin restricciones que no garantice. Se prueba con `JsonSchema.Net` 8.0.5, solo como dependencia de pruebas.
- **Campos desconocidos:** el servidor rechazará un informe 1.0 con campos no definidos en el contrato, igual que el esquema. `Kerass.Core` lo hace (D-38), y el servicio responde 422 (D-39).
- **Por qué:** no existe ninguna otra versión del contrato. La 8.0.5 tiene licencia MIT; desde la serie 9, la licencia pide una cuota a quien supera ciertos ingresos.
- **Diseño anterior:** aceptar también versiones 1.x posteriores y descartar los campos desconocidos.
- **Alternativa descartada:** la última versión de la biblioteca, por su licencia.
- **Consecuencia:** un campo nuevo exige una versión nueva del esquema, y el servidor deberá admitirla antes de que los agentes la envíen. La biblioteca queda fijada en una serie antigua, algo aceptable porque solo lee archivos del repositorio.
- **Situación:** esquema implementado y probado. Quedan tres [mejoras pendientes](../CONTRATO.md#mejoras-pendientes), sin autorizar.

### D-38. Validador con intérprete propio del esquema

*Aprobada el 24 de diciembre de 2026, para el bloque 2B.*

- **Decisión:** `Kerass.Core` valida los informes interpretando `contracts/report.schema.json`, incrustado al compilar. El intérprete admite solo las construcciones que usa ese esquema y falla al cargar ante cualquier otra.
- **Por qué:** mantiene una sola fuente de verdad sin exponer una biblioteca externa a datos de fuera.
- **Alternativas descartadas:** repetir las reglas en C#, porque habría dos definiciones que mantener iguales; usar `JsonSchema.Net` en el servidor, porque es una serie antigua que se aceptó solo para leer archivos del repositorio (D-37). En las pruebas hace de árbitro.
- **Límites:** 256 KB, 200 comprobaciones, 200 hallazgos y 8 niveles. Son del servidor, no del contrato.
- **Plazos:** dos segundos por informe y uno por patrón, sin que un patrón pueda superar lo que le queda al informe. Si se agotan, el informe no se acepta y el error es de categoría `Timeout`.
- **Patrones:** solo los que significan lo mismo en JavaScript y en .NET; los demás impiden cargar el esquema.
- **Errores:** sin valores del informe ni nombres de campos desconocidos.
- **Aplazado:** las clases de C# con la estructura del informe. Validar no las necesita; se decidirán cuando haya que guardar informes.
- **Consecuencia:** el intérprete es código propio que hay que mantener, y ampliar si el esquema usa construcciones nuevas.
- **Situación:** [implementado y probado](../SERVIDOR.md#kerasscore-el-validador). Bloque 2B completado y aprobado el 24 de diciembre de 2026.

### D-39. Recepción HTTP provisional

*Aprobada el 24 de diciembre de 2026, para el bloque 2C.*

- **Ruta:** `POST /api/v1/agent/reports/validate`. Un informe válido recibe 200 con `{"status":"valid","stored":false}`. No se usa la ruta definitiva porque su 202 significa «guardado», y aquí no se guarda nada.
- **Plazo de validación agotado (`Timeout`):** 503 con `Retry-After`. No demuestra que el informe sea incorrecto; con un 422, el agente lo apartaría y podría perderse uno correcto.
- **Recepción lenta:** 408 si el cuerpo tarda más de 30 segundos en llegar. Es otro plazo, distinto del de validación.
- **Duplicados:** no se detectan. Validar dos veces no tiene efectos, y una lista en memoria se perdería al reiniciar. Llegará con la base de datos.
- **Límite:** 60 peticiones por minuto en total. No distingue equipos, porque todavía no hay identidad.
- **Acceso:** sin autenticación, publicada solo en `127.0.0.1` y solo con datos ficticios.
- **Errores:** *Problem Details* con código propio y lugar del error, sin nada de lo recibido. En los registros, solo resultado, tamaño y duración (ampliado en D-40 para los errores 500).
- **Riesgos aceptados:** un solo cliente puede agotar el cupo de todos; cualquier programa de este equipo puede usar la ruta; y un informe que siempre agotara el plazo se reintentaría hasta caducar en la cola del agente.
- **Consecuencia:** adelanta una parte de los límites y del formato de errores de la entrega 6. La ruta se retirará cuando exista la definitiva.
- **Situación:** bloque 2C completado y aprobado el 24 de diciembre de 2026. **Ruta retirada en el bloque 4C**, sustituida por la [definitiva](../SERVIDOR.md#recepción-de-informes) (D-45).

### D-40. Resistencia de la recepción HTTP

*Aprobada el 24 de diciembre de 2026, para el bloque 2D.*

- **Cupo:** ventana deslizante de 60 peticiones por minuto, en tramos de un segundo. Una ventana fija admitía una ráfaga doble al cambiar de minuto.
- **Errores 500:** se registran además el tipo de excepción y el método, que son nombres del código. Nunca el mensaje ni datos recibidos. Amplía D-39.
- **Conexiones:** 100 simultáneas como máximo y 10 segundos para enviar las cabeceras. El mismo plazo se aplica a las conexiones que no envían nada; si no, bastaría con callar para ocuparlas más tiempo.
- **Validaciones:** cuatro a la vez. Si no queda un hueco en 2 segundos, 503 con `Retry-After`.
- **Contenedor:** 1 CPU y 100 procesos e hilos, además de los 256 MB que ya tenía.
- **Apagado:** 5 segundos para terminar lo pendiente. `compose.yaml` fija 10 antes del cierre forzado, porque el Docker de este equipo lo forzaba a los 3.
- **Pruebas:** una espera los 30 segundos reales de recepción. El acceso desde otro equipo se comprueba a mano, con un móvil.
- **Alternativa descartada:** medir primero y limitar solo si hiciera falta. El resultado dependería de este equipo.
- **Consecuencia:** son valores iniciales. Si se usa con más equipos, habrá que revisarlos: la medición de la entrega 8 (D-54) no incluye envíos simultáneos.
- **Situación:** [implementado y probado](../SERVIDOR.md#casos-hostiles-bloque-2d), incluida la prueba desde un móvil, que no pudo acceder. Bloque 2D completado y aprobado el 24 de diciembre de 2026.

### D-41. Un único informe real

*Aprobada el 24 de diciembre de 2026, para el bloque 2E.*

- **Decisión:** excepción única a los [controles exigidos antes de recibir informes](SECURITY.md#10-controles-mínimos-por-etapa), para enviar **un** informe real del agente al servicio local, sin HTTPS ni credencial.
- **Por qué:** los ejemplos ficticios no demuestran que la salida real del agente cumpla el contrato por el recorrido completo.
- **Condiciones:** solo en `127.0.0.1`; inspección automática y revisión humana antes de enviar; sin guardar el informe; sin reintentos; sin cambiar el agente, el contrato ni los ejemplos. El envío lo hizo el usuario, sin mostrar el contenido a herramientas externas.
- **Alcance:** la excepción **está agotada**. No autoriza otro envío ni la recepción habitual, que siguen exigiendo todos los controles.
- **Situación:** [completada](../SERVIDOR.md#informe-real-bloque-2e). El informe fue aceptado y no quedó guardado.

### D-42. Base de datos y aislamiento

*Aprobada el 24 de diciembre de 2026, para la entrega 3.*

- **Acceso:** `Npgsql` y SQL propio, sin Entity Framework Core (cambia la recomendación de P-9). Son pocas consultas, y permisos, RLS e inserción sin duplicados exigen SQL de todos modos. **Alternativa:** EF Core, más cómodo con muchas tablas, pero oculta lo que aquí interesa controlar y aprender.
- **Tablas:** `organizations`, `devices` y `reports`. Los informes y el registro de recepción comparten tabla, lo que simplifica D-22: separarlos solo compensa con particiones.
- **Aislamiento:** aprueba D-12. RLS en las tres tablas desde el principio, también por equipo. El contexto se fija en cada transacción; sin él no se ve nada.
- **Cuentas:** propietaria, API y administración. La de la API no es propietaria ni tiene `BYPASSRLS`.
- **Identificadores:** aprueba D-20 para el servidor: `device_id` lo asigna él, al azar.
- **Duplicados:** clave única de organización, equipo e informe, y huella SHA-256 de los bytes recibidos. Los mismos datos con otros espacios cuentan como otro contenido; el agente reenvía el mismo archivo, así que no le afecta.
- **Migraciones:** archivos SQL numerados que aplica un contenedor aparte con la cuenta propietaria. La API nunca tiene esa contraseña.
- **Red:** sin puerto publicado, en una red interna de KERASS.
- **Conservación:** contenido, 7 días salvo el último informe de cada equipo; resto de la fila, 30 días. La limpieza está en D-54.
- **Qué no autoriza:** conectar la ruta HTTP al guardado ni recibir informes reales.
- **Límite:** RLS protege de errores del programa, no de una API completamente controlada por un atacante.
- **Situación:** [implementada y probada](../SERVIDOR.md#base-de-datos-entrega-3), con 396 pruebas correctas de 396. Entrega 3 completada y aprobada el 24 de diciembre de 2026, con [limitaciones pendientes](../SERVIDOR.md#limitaciones).

### D-43. Identidad y credenciales de los equipos

*Aprobada el 24 de diciembre de 2026, para la entrega 4.*

**Alta y credenciales**

- **Alta manual:** una herramienta de consola, ejecutada en el servidor, emite un código para cada equipo.
- **Código:** 256 bits aleatorios, un solo uso y 15 minutos. Vinculado a una organización **y a una ficha de equipo**. Se consume de forma atómica.
- **Identidad:** el `installation_id` aleatorio que ya crea el agente. Nunca nombre del equipo, usuario, IP, MAC ni número de serie.
- **Credencial:** individual, de 256 bits, sin caducidad automática. Una activa por equipo como máximo. Aprueba para la fase 3 la recomendación D-11; el paso a mTLS sigue pendiente.
- **Servidor:** guarda solo hashes SHA-256. La organización y el equipo salen del código o de la credencial, nunca de lo que diga el agente.
- **Verificación:** en cada petición y sin caché, así que revocar tiene efecto inmediato. Toda ruta exige credencial salvo salud y alta; también la provisional de D-39.
- **Renovación:** una nueva alta sobre la misma ficha, que revoca la credencial anterior en la misma transacción. Sin renovación automática.
- **Reinstalación:** conserva la ficha y el historial. **Nunca se crea una ficha nueva automáticamente.**

**Permisos**

- **API:** solo puede ejecutar dos funciones de PostgreSQL, una para el alta y otra para autenticar. No accede a las tablas de códigos y credenciales.
- **Administración:** usa `kerass_admin`. Emite códigos y revoca, pero no crea credenciales ni lee hashes. Puede listar todas las organizaciones, **solo con identificador, nombre y fecha**. Amplía lo que D-42 permitía a esa cuenta.

**Comunicaciones**

- **HTTPS adelantado** de la entrega 7 a la 4, atendido **directamente por la API, sin Caddy**. Con un proxy, la credencial viajaría sin cifrar entre él y la API.
- **Sin HTTP ni redirección** al terminar el bloque 4A. Antes de retirar HTTP hay que comprobar HTTPS y la confianza en el certificado.
- **Certificado de desarrollo:** se confiará en él solo para el usuario actual de Windows, con autorización previa cuando llegue ese paso.
- **Alcance:** la API sigue solo en `127.0.0.1`. La primera prueba de integración del agente será en el Windows anfitrión. No se abrirá a la red para probar desde una máquina virtual.

**Agente**

- **Cambio autorizado:** en el bloque 4D, exclusivamente el alta y el almacenamiento protegido de la credencial. **Sin envío de informes.**
- **Protección:** DPAPI ligado a la cuenta que ejecuta el agente, y permisos restringidos en el archivo. Sin necesidad de ser administrador.

**Por qué:** un código por equipo evita una clave común, cuya filtración comprometería a todos. Las dos funciones impiden que una API comprometida cree credenciales sin un código válido.

**Alternativas descartadas:** Caddy, que deja un tramo sin cifrar y añade una pieza; DPAPI de ámbito de máquina, que cualquier usuario del equipo podría descifrar; renovación automática, que exige estados intermedios sin necesidad actual.

**Límites:** una credencial robada sirve desde otro equipo hasta revocarla. Si el agente pasa a otra cuenta de Windows, habrá que darlo de alta de nuevo. Quien puede usar Docker en el servidor controla KERASS.

**Orden:** 4A, HTTPS; 4B, base de datos y herramienta administrativa; 4C, alta y autenticación; 4D, agente. Cada bloque necesita su propia autorización.

**Situación:** diseño aprobado. Bloque 4A validado y cerrado: la API solo atiende HTTPS. [Está verificado en PowerShell 5.1, `curl.exe` y Chrome](../SERVIDOR.md#https), con el certificado instalado solo para el usuario actual. Lo demás, sin implementar.

> [D-44](#d-44-base-de-datos-de-identidad-y-herramienta-administrativa) detalla el bloque 4B.

### D-44. Base de datos de identidad y herramienta administrativa

*Aprobada el 24 de diciembre de 2026, para el bloque 4B. Desarrolla D-43.*

**Modelo de datos**

Lo añadirá `0002_identity.sql`, sin modificar `0001_initial.sql` ni ninguna fila existente. Las tres tablas llevan `organization_id` y RLS con `FORCE`.

| Tabla | Campos propios | Garantías de la base de datos |
|---|---|---|
| `enrollment_codes` | `id`, `device_id`, `code_hash`, `created_at`, `expires_at`, `used_at`, `cancelled_at` | Hash de 32 bytes y único. No puede estar usado y cancelado a la vez. Un código abierto por equipo |
| `agent_credentials` | `id`, `device_id`, `secret_hash`, `created_at`, `revoked_at` | Hash de 32 bytes y único. Una credencial activa por equipo |
| `audit_log` | `id` numérico, `device_id` opcional, `occurred_at`, `actor`, `action` | Lista cerrada de acciones. Índice por organización y orden |

- **Relaciones:** códigos y credenciales apuntan a la pareja de organización y equipo. La auditoría no tiene clave foránea al equipo, para conservarse aunque se borre la ficha.
- **Uno por equipo:** lo impone un índice único parcial, que solo cuenta las filas abiertas o activas.
- **Caducidad:** los 15 minutos los fija PostgreSQL; la herramienta no puede cambiarlos.
- **Estado del equipo:** se calcula al consultar, no se guarda.

**Permisos**

- **Administración:** lista las organizaciones; crea fichas y códigos, cancela códigos, revoca credenciales y lee la auditoría de la organización indicada. No lee hashes, no crea credenciales y no ejecuta las dos funciones.
- **Sin marcha atrás:** las políticas solo permiten pasar de abierto a cancelado y de activo a revocado, nunca al revés.
- **API:** solo ejecuta las dos funciones de D-43. No accede a estas tablas.
- **Funciones:** se ejecutan con los permisos de la propietaria, con ruta de búsqueda fija, sin acceso público, con respuesta mínima y borrando el contexto al terminar. Las políticas de la propietaria solo alcanzan el código o la credencial presentados y su equipo.
- **Bloqueo:** alta, emisión y revocación bloquean primero la ficha del equipo, para que no se crucen.

**Secretos**

- 32 bytes del generador criptográfico de .NET, con prefijo `kerass_enroll_` o `kerass_agent_`. PostgreSQL recibe solo el hash SHA-256, nunca el secreto.
- El código se muestra una vez. El contenedor de la herramienta no guarda registros, y si la salida está redirigida se niega **antes** de crear el código.

**Herramienta**

Proyecto `Kerass.Admin`, sin paquetes nuevos, en un contenedor que dura lo que la orden. Solo está en la red interna y solo tiene la contraseña de `kerass_admin`.

| Orden | Qué hace |
|---|---|
| `organization create` y `organization list` | Crea o lista organizaciones |
| `device create` y `device list` | Crea una ficha o lista los equipos con su estado |
| `device enroll` | Cancela el código abierto anterior y emite otro. La credencial vigente sirve hasta que se use el nuevo |
| `device revoke` | Revoca la credencial y cancela el código pendiente |
| `audit list` | Muestra las últimas acciones de una organización |

**Seis decisiones que precisan las anteriores**

1. **`installation_id`:** se retira a `kerass_admin` el permiso para fijarlo o cambiarlo, que tenía desde la entrega 3. Solo lo fija el alta.
2. **Contenido de la auditoría:** la cuenta usada, sin persona ni dirección IP, y solo operaciones completadas. La herramienta usa una cuenta común y no conoce a la persona. Los intentos fallidos irán a los registros técnicos en 4C, porque un código desconocido no pertenece a ninguna organización. Precisa lo previsto en [SECURITY.md](SECURITY.md#8-auditoría).
3. **Conservación de la auditoría:** 1 año. La limpieza está en D-54.
4. **`installation_id` ya asociado a otra ficha de la organización:** se rechaza el alta sin gastar el código. Obliga a usar la ficha correcta y conserva el historial.
5. **Código:** la lógica de equipos va en `Kerass.Storage`. `Kerass.Core` no cambia y sigue sin dependencias.
6. **`deploy/.env`:** se restringirán sus permisos a la cuenta del usuario, los administradores y el sistema, en el bloque 4B.4. Ahora hereda permisos que dejan leerlo y modificarlo a cualquier usuario de este Windows.

**Tres condiciones adicionales**

1. **Auditoría inmutable:** las operaciones normales no pueden modificar ni borrar sus entradas. Cada operación y su entrada se confirman en la misma transacción.
2. **Alta completamente atómica:** si falla cualquier paso, incluida la auditoría, no se consume el código ni se modifica la credencial anterior.
3. **Sin migrar el entorno del usuario:** `0002_identity.sql` no se ejecutará en él hasta que autorice expresamente el bloque 4B.4. Las pruebas de 4B.1 usan bases desechables.

**Consecuencias**

- `docker compose up` aplica las migraciones pendientes. **Desde que exista `0002` y hasta autorizar 4B.4, no se debe ejecutar en el entorno del usuario.**
- La limpieza de la auditoría al cumplir 1 año es la única excepción a su inmutabilidad. El procedimiento está en D-54.
- Hay que adaptar tres comprobaciones existentes: dos exigen que la administración no vea otras organizaciones, lo que D-43 ya permite, y otra contiene la lista exacta de tablas.
- Añadir un proyecto obliga a descargar de nuevo los mismos paquetes de NuGet, con las mismas versiones.

**Bloques**

| Bloque | Contenido | Terminado cuando |
|---|---|---|
| 4B.1 | Migración `0002`, funciones, permisos y arreglo de los volúmenes vacíos que dejan las migraciones | Pasan las pruebas de base de datos y la de actualización desde `0001` con datos ficticios, en bases desechables |
| 4B.2 | Secretos y operaciones administrativas en C# | Pasan las pruebas de concurrencia, auditoría y filtraciones |
| 4B.3 | Herramienta de consola y su contenedor | Funcionan todas las órdenes contra la base de pruebas |
| 4B.4 | Aplicar `0002` en el entorno del usuario, proteger `deploy/.env`, prueba manual y documentación | El usuario comprueba el recorrido con datos ficticios, y los datos previos no cambian |

Cada bloque termina con todas las pruebas correctas y necesita su propia autorización.

**Alternativa descartada:** auditar con disparadores de PostgreSQL. Son más difíciles de saltarse, pero ocultan lógica. En su lugar, cada operación anota su entrada, con permisos que impiden falsear la cuenta o la hora.

**Límites:** quien puede usar Docker en el servidor controla KERASS, también la auditoría. Quien vea un código vigente puede usarlo antes que el equipo legítimo; se corrige revocando y emitiendo otro.

**Situación:** 4B.1 [implementado y probado](../SERVIDOR.md#base-de-datos-de-identidad-bloque-4b1), y 4B.2 y 4B.3, [también](../SERVIDOR.md#herramienta-de-administración-bloques-4b2-y-4b3), en bases desechables. 4B.4 [aplicado al entorno del usuario](../SERVIDOR.md#entorno-del-usuario-bloque-4b4) el 24 de diciembre de 2026, tras comprobar una copia de seguridad. El usuario ha comprobado el recorrido manualmente. **Bloque 4B cerrado.**

### D-45. Alta, recepción guardada e integración con LEVIAIR

*Aprobada el 24 de diciembre de 2026. Solo está autorizada la implementación de 4C.*

**Bloque 4C**

- Une el alta y la autenticación de D-43 con el guardado de informes, que era el núcleo de la entrega 5. Sin migraciones nuevas.
- **Código y credencial** viajan en `Authorization: Bearer`. Un 401 no dice el motivo.
- **Doble comprobación** de la credencial: antes de leer el informe y en la transacción que lo guarda.
- **Límites:** 600 informes por minuto entre todos, 60 por equipo y 4 a la vez por equipo; 10 altas por minuto.
- **Se retira la ruta provisional** de D-39, como estaba previsto.
- **Aplazado:** último estado, hora efectiva y consulta de informes con la herramienta, previstos en la entrega 5. Los dos primeros llegaron en 3B.1 (D-46) y la consulta, en [D-51](#d-51-consulta-de-informes-y-del-último-estado).

**Integración con LEVIAIR (bloque 3B)**

- La API de KERASS llama a la de LEVIAIR mediante un adaptador, desde una tarea propia, sin servicios nuevos ni cambios en LEVIAIR.
- Cuenta técnica con rol `user` en LEVIAIR.
- Una incidencia abierta por equipo, regla y objeto. Solo los hallazgos críticos crean ticket; KERASS no los cierra ni los comenta.
- La incidencia y el encargo del ticket se guardan juntos. Una referencia única en el título permite buscar el ticket antes de reintentar.
- No se envían el informe completo, identificadores internos, credenciales, direcciones IP, usuarios ni nombres DNS.
- El contrato JSON no cambia.
- **3B.1:** incidencias, encargos, adaptador y LEVIAIR simulado. **3B.2:** prueba con una copia desechable de LEVIAIR y activación. Usar el LEVIAIR real necesita una autorización aparte.

**Orden:** 4C, 3B.1, 3B.2 y 4D. Cada uno necesita su autorización.

**Límites:** lo que se sabe de LEVIAIR sale de leer su código; no se ha probado su API. Una petición cortada que LEVIAIR termine muy tarde podría duplicar un ticket.

**Situación:** 4C [implementado y probado](../SERVIDOR.md#alta-y-recepción-guardada-bloque-4c) en bases desechables, aprobado y aplicado al entorno del usuario en la entrega 2 de 3B.3 (D-48). 3B.1, en [D-46](#d-46-incidencias-y-envío-de-tickets). Lo demás, sin implementar.

### D-46. Incidencias y envío de tickets

*Aprobada el 24 de diciembre de 2026, con autorización para implementar 3B.1. Desarrolla la parte de LEVIAIR de D-45.*

1. **Lógica en `Kerass.Core`,** en archivos nuevos y sin tocar el validador.
2. **Evaluación en la transacción que guarda el informe.** O quedan el informe, la incidencia y el encargo, o no queda nada.
3. **Un problema resuelto antes del primer intento cancela su encargo.** Después, el envío sigue.
4. **Un problema que reaparece** es otra incidencia y otro ticket.
5. **Paquetes:** se permite volver a descargar los mismos al compilar la imagen. No hay ninguno nuevo.

**Cómo se aplica**

- **Cierre con dos informes correctos seguidos.** Hace falta una prueba de que está bien. Lo no medido reinicia la cuenta y los informes atrasados no cuentan.
- **Cola en PostgreSQL y tarea en la API,** sin servicios nuevos (D-01). Un envío a la vez por organización.
- **Ante la duda, buscar antes de crear,** tras esperar 2 minutos. La reserva dura 2 minutos y 45 segundos: los 45 de un intento más esa espera. La propuesta decía 2 minutos.
- **Límite de 20 tickets por hora.** Una cuenta rechazada pausa todo hasta que alguien lo reanude.
- **LEVIAIR solo por HTTPS,** salvo dentro del mismo equipo o contenedor.
- **Migraciones `0003` y `0004`,** probadas solo en bases desechables.

**Límites:** el simulador se ha escrito leyendo el código de LEVIAIR. Un ticket que LEVIAIR termine de crear después de la espera podría quedar duplicado.

**Pendiente para 3B.2** (resuelto en D-47 y D-48): cómo llega la API a LEVIAIR desde su contenedor, porque `127.0.0.1` es allí el propio contenedor; la cuenta técnica y la categoría; y probar con una copia desechable.

**Situación:** [implementado](../SERVIDOR.md#incidencias-y-tickets-bloque-3b1) y validado con la imagen definitiva y el simulador, también matando la API durante un envío. Aplicado al entorno del usuario en la entrega 2 de 3B.3 (D-48). **Bloque 3B.1 aprobado y cerrado** el 24 de diciembre de 2026.

### D-47. Prueba con una copia aislada de LEVIAIR

*Aprobada el 24 de diciembre de 2026, con autorización para implementar 3B.2.*

1. **Origen:** código del commit `b842aa6` con `git archive` y copia de `vendor` en solo lectura. Sin descargas ni datos del LEVIAIR real.
2. **HTTPS con un intermediario** solo para pruebas y un certificado propio, que no se instala en Windows. No es un proxy genérico: destino fijo y cuatro peticiones permitidas.
3. **Ningún puerto publicado** en Windows. Redes y volúmenes propios; solo el intermediario está en las dos redes.
4. **Prioridad P3:** se acepta de forma provisional que LEVIAIR no refleje la gravedad.
5. **La conexión con el LEVIAIR real** pasa a un bloque nuevo, 3B.3, sin autorizar.

**Cómo se aplica:** los proyectos de prueba no están en la solución ni en la batería normal, porque necesitan la copia. Se compilan sin red a partir de la imagen de pruebas.

**Situación:** [implementada y probada](../PRUEBA-LEVIAIR.md). El adaptador no necesitó cambios. **Bloque 3B.2 aprobado y cerrado** el 24 de diciembre de 2026.

**Aclarado de paso:** el worker de LEVIAIR se reinicia cada hora a propósito, para no acumular memoria (`--max-runtime`, 3.600 segundos). Era una duda pendiente; no es un fallo.

### D-48. Conexión con el LEVIAIR real

*Diseño aprobado el 24 de diciembre de 2026, con autorización para implementar solo la entrega 1.*

1. **Proxy TLS propio de KERASS**, sin cambiar LEVIAIR. No es genérico: un destino y cinco operaciones.
2. **Red de enlace interna** entre ese proxy y el nginx de LEVIAIR. La primera propuesta metía el proxy en la red de LEVIAIR; se descartó porque desde allí alcanzaba MySQL y PHP.
3. **Desactivada por defecto:** `compose.yaml` no la incluye; está en `compose.itsm.yaml`.
4. **Cada arranque empieza en pausa** (migración `0005`). Solo reanuda una persona, y la base impide que lo haga la API.
5. **Lo acumulado se revisa** uno a uno antes de enviarse. Se aplica a cualquier pausa, también a la de cuenta rechazada.
6. **De 1 a 20 tickets por hora;** 2 para empezar.
7. **En LEVIAIR:** categoría nueva «Monitorización», sin grupo; prioridad P3; y un único ticket ficticio, que quedará allí, para la activación.
8. **Al terminar 3B.3**, el envío se deja en pausa hasta que el agente envíe informes.

**Entregas, cada una con su autorización:** 1, preparación con la copia; 2, actualizar KERASS real sin integración; 3, conexión en pausa, con la cuenta y la red de enlace; 4, activación controlada; 5, cierre.

**Situación el 24 de diciembre de 2026:** **bloque 3B.3 aprobado y cerrado**, con sus cinco entregas [ejecutadas](../INTEGRACION-LEVIAIR.md#en-los-entornos-reales). Se creó un único ticket ficticio, INC-000011, con el límite en 1 por hora. Al terminar se desconectó la red de enlace y se detuvo KERASS, con el envío en pausa. Volver a conectarlos o reanudar necesita autorización.

### D-49. Alta y credencial en el agente

*Aprobada el 25 de diciembre de 2026, para el bloque 4D. Desarrolla D-43.*

1. **Alcance:** solo el alta y la credencial. El envío de informes sigue en la entrega 9.
2. **Script aparte,** `Register-KerassAgent.ps1`. El diagnóstico no cambia ni carga el módulo de red; una prueba lo comprueba.
3. **Dirección por defecto:** `https://127.0.0.1:5443`, para evitar los 2 segundos de `localhost`. Se guarda junto a la credencial, sin cambiar `agent.config.json`.
4. **Sustituir un alta** exige pedirlo con `-Replace`.
5. **DPAPI de la cuenta actual** y permisos solo para ella.
6. **Un solo intento,** sin redirecciones ni proxy, y con el certificado siempre validado. Lo que puede fallar en el equipo se comprueba antes de gastar el código.
7. **PowerShell 7** no se instala en el equipo de desarrollo para este bloque.

**Límites:** otro programa de la misma cuenta puede descifrar la credencial. Al cambiar de cuenta hay que repetir el alta. La conexión se fija en TLS 1.2: admitir la 1.3 queda para cuando haga falta.

**Situación:** implementado, [validado en PowerShell 5.1](../AGENTE-POWERSHELL.md#pruebas-del-alta-bloque-4d) y **cerrado**, con un alta ficticia en el entorno del usuario y su revocación comprobada. Después se [validó en PowerShell 7.6.6](../AGENTE-POWERSHELL.md#validación-del-alta-en-powershell-7), en el laboratorio y contra una API imitada, y más tarde [contra la API real](../AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b) con una base desechable.

### D-50. Cola y envío de informes

*Aprobada el 25 de diciembre de 2026, para la entrega 9. Desarrolla D-21 y aprueba, para el agente, P-16.*

1. **Envío manual** con un script aparte, `Send-KerassReport.ps1`. La tarea programada sigue en la entrega 10.
2. **Cola separada y expresa:** solo entra lo que el diagnóstico deja con `-Queue`. Sin ese parámetro, todo funciona como antes. Los informes antiguos nunca se envían solos.
3. **Límites:** 24 horas y 50 MB. La caducidad es necesaria: el servidor toma por actual un informe de más de 25 horas (D-46).
4. **Sin máximo de intentos.** Un fallo temporal nunca aparta un informe, tampoco el 503 por agotar la validación (D-39). Para que no bloquee a los demás, se prueba el siguiente.
5. **Apartar un informe** exige que coincidan el código HTTP y el código propio de KERASS. Ante una respuesta ajena, se conserva.
6. **Primero el más reciente,** con esperas de 5, 10, 20 y 30 minutos y `Retry-After` respetado hasta una hora.
7. **Misma seguridad que el alta** (D-49): credencial con DPAPI, certificado siempre validado y un solo módulo con acceso a la red.
8. **Sin cambios** en el servidor, la base de datos ni el contrato. `queued_reports` y `dropped_reports` ya existían; ahora se rellenan si se usa la cola.

**Qué no autoriza:** enviar informes reales, programar el envío ni volver a conectar con LEVIAIR.

**Límites:** si un equipo pasa a otra organización del mismo servidor, el agente no lo sabe, y lo pendiente llegaría a la nueva. Otro programa de la misma cuenta puede alterar la cola.

**Situación:** implementado y [validado en PowerShell 5.1](../AGENTE-POWERSHELL.md#pruebas-del-envío-entrega-9), con informes ficticios y una base desechable. También [validado en PowerShell 7.6.6](../AGENTE-POWERSHELL.md#validación-del-envío-en-powershell-7), en el laboratorio y contra una API imitada, y [contra la API real](../AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b) con una base desechable. En la 5.1 se ha [validado contra el servicio KERASS real](../AGENTE-POWERSHELL.md#validación-contra-el-kerass-real), con su base permanente y un informe ficticio; en la 7 [está pendiente](../AGENTE-POWERSHELL.md#qué-falta-por-probar-del-envío) y requiere autorización.

### D-51. Consulta de informes y del último estado

*Aprobada el 25 de diciembre de 2026, para la entrega 5. Completa D-45 y D-46.*

1. **Dos órdenes en la herramienta de administración:** `device status`, con el último estado de cada equipo, y `report list`, con los últimos informes recibidos de uno.
2. **Solo lectura,** impuesta también por PostgreSQL en cada consulta. No bloquean filas ni dejan entrada en la auditoría.
3. **El estado no se vuelve a calcular:** es el que se guarda al recibir cada informe, con la misma hora efectiva que las incidencias.
4. **El reloj equivocado se señala** con la regla que ya existía en `Kerass.Core`, sin guardar ningún dato nuevo.
5. **Datos mínimos:** no muestran el contenido del informe, su huella ni el identificador de la instalación. No hay una orden para ver un informe entero.
6. **Se mantiene el índice por hora de recepción,** que es el orden de la lista.
7. **Sin cambios** en la API, `Kerass.Core`, la base de datos ni el contrato.

**Límites:** `device status` muestra lo último que se supo, no si el equipo sigue enviando.

**Situación:** implementada y [probada en una base desechable](../SERVIDOR.md#consulta-de-informes-entrega-5). Después se ha [comprobado en la base real](../SERVIDOR.md#en-la-base-real), con autorización, solo para leer y con datos ficticios: los resultados coinciden con PostgreSQL y las 12 tablas quedaron idénticas. Con ella, la entrega 5 está **completada**.

### D-52. Fallos de la base de datos y descripción de la API

*Aprobada el 25 de diciembre de 2026, para la entrega 6. Completa D-39, D-40 y D-45.*

1. **Las caídas se prueban con un intermediario** entre la API y la base desechable, que corta, congela o pierde una respuesta en un punto exacto. Así son repetibles y no dependen de esperar un tiempo concreto.
2. **`openapi.json` se escribe a mano.** El generador de ASP.NET Core exige otro paquete y apenas vería estas rutas, que leen la petición directamente.
3. **Una prueba provoca cada respuesta** y la compara con el documento. Añadir una ruta o un error sin documentarlo hace fallar las pruebas.
4. **La API no lo publica:** sería una ruta más sin credencial, y nadie la necesita.
5. **El informe no se describe dos veces:** se remite a `report.schema.json`, que no cambia.
6. **La base real no se somete a fallos provocados.** No aportaría nada nuevo y arriesgaría sus datos.

**Límites:** las cifras de los límites aparecen en el documento solo como texto y no se comparan con el código. Un alta cuya respuesta se pierde gasta el código; hay que emitir otro (D-43).

**Situación:** implementada y [probada](../SERVIDOR.md#fallos-y-límites-entrega-6), sin cambios en la API, `Kerass.Core`, `Kerass.Storage`, la base de datos ni el agente. Con ella, la entrega 6 está **completada**.

### D-53. Controles de seguridad antes de recibir informes

*Aprobada el 25 de diciembre de 2026, para la entrega 7. Completa D-40, D-43 y D-52.*

1. **Una orden cancelada por PostgreSQL da 503, no 500.** La API y la base tienen el mismo plazo, 5 segundos, y puede vencer antes cualquiera. Es un fallo pasajero en los dos casos. Los demás errores de la base, como un dato rechazado o un permiso que falta, siguen siendo 500.
2. **Los plazos no cambian.** Separarlos solo haría más raro el problema; reconocer la cancelación lo resuelve siempre.
3. **TLS se comprueba de dos formas:** qué versiones configura la API y qué responde el servidor. La imagen de .NET ya rechaza TLS 1.0 y 1.1, así que con la segunda sola no se notaría un cambio en la API.
4. **La configuración de los contenedores se comprueba con un script,** `deploy/Test-KerassDeployment.ps1`, que lee los archivos sin arrancar nada ni abrir `deploy/.env`. Un servicio nuevo lo hace fallar hasta que se decidan sus redes.
5. **Cerrar la entrega 7 no autoriza informes reales.** Exige una decisión aparte.

**Alternativas descartadas:** subir el plazo de la API por encima del de PostgreSQL, que habría dado 500 siempre sin la corrección; y probar un certificado caducado desde Windows, que exigiría instalar otro certificado de confianza.

**Límites:** el script no vigila los contenedores en marcha ni el cortafuegos. Las pruebas de integración pueden fallar de forma aislada con el equipo muy ocupado ([detalle](../SERVIDOR.md#controles-de-seguridad-entrega-7)).

**Situación:** implementada y probada en bases desechables. Solo cambió `AgentRequest.cs` en el servicio; `Kerass.Core`, `Kerass.Storage`, la base de datos, el contrato y el agente siguen igual. La corrección está en el servicio del usuario desde el [bloque 10C](../SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3). Con ella, la entrega 7 está **completada**.

### D-54. Conservación, copias y capacidad

*Aprobada el 25 de diciembre de 2026, para la entrega 8. Completa D-01, D-42 y D-44, y resuelve P-15.*

1. **Los plazos los impone la base:** 7 días para el contenido, 30 para la fila y 1 año para la auditoría. Están en las políticas de RLS de `0006`; la herramienta solo pide borrar lo vencido.
2. **Nunca se borra ni se vacía el informe que fija el último estado de un equipo.** Si no consta cuál es, no se toca ninguno.
3. **La auditoría vencida es la única que se puede borrar.** Lo reciente sigue sin poder cambiarse ni borrarse, y cada limpieza que cambia algo queda anotada.
4. **La limpieza es un comando,** `data clean`, por tandas independientes. La API no recibe ningún permiso nuevo.
5. **Primero la copia.** `Invoke-KerassMaintenance.ps1` copia, restaura en una base vacía y sin red, y compara estructura, permisos y datos. Solo después retira copias antiguas y, si se pide, limpia.
6. **Siete copias automáticas,** en una carpeta propia y restringida. Solo se retiran las que ha creado el script.
7. **«Automática» queda resuelto así:** la entrega 8 deja preparados el comando y el script, que se ejecutan a mano. Crear la tarea de Windows, decidir su cuenta y avisar de los fallos es de la entrega 10 y necesita autorización.

**Alternativas descartadas:** un worker o `pg_cron`, porque basta una orden al día; comprobar los plazos solo en C#, porque un error borraría datos; particiones, porque el volumen medido no las necesita; y cifrar las copias con una solución propia, porque gestionar mal la clave sería peor. El cifrado queda pendiente de una decisión.

**Límites:** las copias están en el mismo disco y sin cifrar. Los códigos de alta usados, las incidencias y los tickets no se limpian. `data clean` a mano no exige una copia. Recuperar la base real a partir de una copia no está automatizado: el [procedimiento manual](../SERVIDOR.md#activar-0006-y-volver-atrás), siempre en un volumen nuevo, está ensayado en bases desechables.

**Situación:** implementada y [probada en bases desechables](../SERVIDOR.md#limpieza-copias-y-capacidad-entrega-8). Aplicada al entorno del usuario en el [bloque 10C](../SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3), sin usar la limpieza en él. Con ella, la entrega 8 está **completada**, sin autorizar informes reales.

### D-55. Estado, mantenimiento programado y agente desatendido

*Aprobada el 25 de diciembre de 2026, para los bloques 10A y 10B. Completa D-46, D-49, D-50 y D-54, y aplica D-05 a la tarea programada.*

1. **Dos cuentas distintas.** El mantenimiento usa la del usuario, sin elevar y sin contraseña, porque Docker Desktop depende de su sesión. El agente usa `LocalService`, sin acceso a Docker.
2. **Los instaladores validan por defecto.** Cambiar algo exige pedirlo con `-Action` y confirmarlo.
3. **El mantenimiento se ejecuta cada hora y solo hace lo que toca,** cada 20 horas. Así un fallo se reintenta sin más piezas. Limpiar sin copiar solo vale con una copia propia, comprobada, intacta y reciente.
4. **Solo la base y la API se reinician solas,** con `unless-stopped`. `migrate`, nunca: ningún arranque aplica migraciones.
5. **El estado distingue detenido, no disponible y correcto.** Una avería pesa más que una parada, y una parada con normalidad no genera avisos.
6. **El aviso es una notificación local de Windows,** sin servicios externos. Si no se puede mostrar, se anota y se reintenta.
7. **El agente reúne diagnóstico, cola y envío en una ronda,** con procesos separados que se pueden cortar. El diagnóstico sigue sin usar la red.
8. **Limpieza del agente:** 7 días para `reports` y 30 para `rejected`. Nunca lo pendiente, lo más reciente ni lo que no se pueda fechar.
9. **El alta desatendida recibe el código en un archivo protegido** que se borra al leerlo, nunca en la orden.

**Alternativas descartadas:** guardar la contraseña de una cuenta para funcionar sin sesión; ejecutar el agente como `LocalSystem`; avisar por correo, que exigiría otra credencial; y usar `docker compose up` para arrancar, porque migraría.

**Límites:** el mantenimiento necesita la sesión iniciada y Docker abierto. `LocalService` la comparten otros servicios de Windows, que podrían leer la credencial del agente. Las dos tareas, la notificación y la instalación no se han probado de verdad.

**Situación:** implementada y probada en entornos desechables ([servidor](../SERVIDOR.md#operación-bloque-10a) y [agente](../AGENTE-POWERSHELL.md#pruebas-de-la-ejecución-automática-bloque-10b)), con los [mismos resultados en PowerShell 5.1 y 7.6.6](../AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b). El servidor real está [activado](../SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3), con el reinicio de la base y la API (10C, fases 1 a 3). La tarea de mantenimiento está instalada (D-56). **No hay ningún agente instalado.** Falta autorizar la prueba en el laboratorio (10D). No autoriza informes reales.

### D-56. Comprobación de la tarea de mantenimiento

*26 de diciembre de 2026. Elecciones tomadas al preparar la tarea de 10C, por encargo del usuario. Completa D-54 y D-55 sin cambiar la cuenta, la frecuencia ni los plazos.*

1. **La tarea instalada se compara con la que crearía el instalador,** no con una lista aparte. La cuenta se compara por su identificador, porque Windows puede devolver el nombre sin dominio.
2. **Instalar incluye comprobar.** Si lo guardado no es lo previsto, se retira.
3. **Sin `-Clean` por defecto.** Con él, la base tiene que estar en marcha y al día en ese momento. Para copiar basta con que Docker vuelva más tarde.
4. **Sin reintentos propios de Windows:** la repetición de cada hora ya lo es.
5. **No se retira una tarea en marcha,** porque retirarla no detiene lo que ya ha empezado.
6. **Una carpeta de copias abierta a otros se avisa sin escribir en ella.** Como no se puede recordar cuándo se avisó, el aviso se repite cada hora.

**Límite:** la última ejecución que muestra Windows es, según lo esperado, la del segundo paso, el estado; con una tarea real solo se ha visto cuando los dos terminan bien. Los fallos de la copia se leen en su registro. Los avisos dependen de las notificaciones de Windows, hoy desactivadas en el equipo de desarrollo.

**Situación:** implementada y [probada con un Programador de tareas simulado](../SERVIDOR.md#tarea-de-mantenimiento-preparación-bloque-10c). [Instalada](../SERVIDOR.md#instalación-de-la-tarea-de-mantenimiento) en el entorno del usuario el 26 de diciembre de 2026, sin `-Clean`.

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

#### D-02. El agente inicia siempre la comunicación

- **Recomendación:** HTTPS saliente, informes cada 5 minutos y consulta de órdenes cada 60 segundos en la fase 4.
- **Alternativas:** WinRM o SSH desde el servidor, que exigen puertos y credenciales potentes; WebSocket, gRPC permanente y MQTT, más complejos.
- **Consecuencia:** las órdenes pueden tardar hasta un minuto.

#### D-05. Agente sin privilegios de administrador

- **Recomendación:** `LocalService` para la tarea programada, aprobada en D-55, y cuenta virtual para el servicio.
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

> El secreto individual está aprobado en [D-43](#d-43-identidad-y-credenciales-de-los-equipos). El paso a mTLS sigue siendo una recomendación.

- **Recomendación:** secreto individual al crear el servicio central (fase 3) y certificados antes de la fase 4 o de un uso real.
- **Alternativas:** clave compartida, que compromete todo si se filtra; mTLS desde el primer día, que añade gestión de certificados antes de tener algo que proteger.
- **Consecuencia:** habrá que migrar las credenciales existentes.

#### D-12. Organizaciones separadas desde el modelo inicial

> Aprobada para el servicio central en [D-42](#d-42-base-de-datos-y-aislamiento).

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

#### D-16. Actualizaciones manuales al principio

- **Recomendación:** sin actualización automática hasta tener un diseño de seguridad propio.
- **Alternativa:** descarga y ejecución automáticas desde el servidor, que equivale a ejecución remota de código y choca con R-6.
- **Consecuencia:** no es práctico para muchos equipos, algo aceptable en el laboratorio.

#### D-20. Identificadores aleatorios

> Aprobada para el servidor en [D-42](#d-42-base-de-datos-y-aislamiento). El `installation_id` del agente ya funciona así.

- **Recomendación:** `installation_id` generado al azar en el equipo y `device_id` asignado por el servidor en el alta. Ninguno se calcula a partir de datos del equipo.
- **Alternativas:** nombre del equipo, que cambia y a menudo contiene el nombre de una persona; dirección MAC, número de serie o SID, que permiten rastrear el equipo fuera de KERASS; `MachineGuid`, que puede repetirse en equipos clonados.
- **Consecuencia:** tras reinstalar, un administrador debe vincular el equipo con su ficha anterior para conservar el historial.

#### D-21. Cola local, reintentos y recuperación

> Aprobada para el envío manual e implementada en [D-50](#d-50-cola-y-envío-de-informes).

- **Recomendación:** esperas de 5, 10, 20 y 30 minutos como máximo; estado guardado en disco; escritura en archivo temporal y posterior cambio de nombre.
- **Alternativas:** reintentar sin pausa, que satura al servidor cuando vuelve; reintentar solo en memoria, que pierde datos al reiniciar.
- **Consecuencia:** el servidor puede recibir informes antiguos y debe tratarlos por la hora de medición.

#### D-22. Registro de recepción contra duplicados

> Sustituida por [D-42](#d-42-base-de-datos-y-aislamiento): una sola tabla, sin particiones.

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
| JSON Schema común | Un único esquema | Creado en la fase 3A; el agente no lo usa | Resuelto (D-27, D-37) |

### Panel y alcance del servicio central

El panel de monitorización no tiene fase asignada. El alcance propuesto para el servicio central está en [PHASE-3.md](PHASE-3.md). De esa propuesta solo están aprobadas las decisiones D-01, D-06, D-07, D-15 y D-34 a D-55; el resto se decidirá antes de la entrega correspondiente.

### Para fases posteriores

| Cuestión | Antes de |
|---|---|
| Repetir el fallo real del DNS en PowerShell 5.1 y probar otras averías reales (D-33) | Sin fecha |
| Validar el agente en Windows 11 (D-32) | Sin fecha; requiere hardware compatible |
| Probar el alta y el envío desde PowerShell 7 contra el servicio KERASS real (D-49 y D-50) | Usarlos con esa versión; requiere autorización expresa |
| Decidir cuándo se admiten informes reales | Sin fecha; requiere autorización expresa. Las entregas 7 y 8 están completadas (D-53 y D-54); conviene programar antes la limpieza y las copias en el entorno real |
| Instalar el agente programado y probarlo con `LocalService` (D-55) | Bloque 10D; requiere autorización expresa |
| Cifrar las copias y guardar una fuera del equipo (D-54) | Uso real |
| Volver a conectar con LEVIAIR y reanudar el envío de tickets (D-48) | Sin fecha; requiere autorización expresa |
| Autorizar las [mejoras pendientes del contrato](../CONTRATO.md#mejoras-pendientes); una exige modificar el agente | Sin fecha |
| Certificado con el nombre del servidor y en el que confíe todo el equipo, no solo el usuario, para el laboratorio y, si hiciera falta, un proxy como Caddy | Entrega 10 de la fase 3 |
| Revisar el resto del diseño del servicio central ([decisiones P-17 y P-18](PHASE-3.md#14-decisiones)) | La entrega que se indica en cada una |
| Asignar fase al panel | Sin fecha |
| Decidir si los tickets críticos deben tener una prioridad mayor que P3; probablemente exija otro rol o un cambio en LEVIAIR. Para 3B.3 se mantiene P3 (D-48) | Sin fecha |
| Retención de incidencias y tickets, y limpieza de los códigos de alta usados | Fase 3 |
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
| Demasiadas tecnologías nuevas a la vez | Fase 1 solo con PowerShell; la fase 3 se divide en entregas pequeñas (D-34) |
| Desarrollar en Windows 10 y dar por bueno Windows 11 | Validarlo cuando haya hardware compatible e indicarlo como pendiente hasta entonces (D-32) |
| Demasiados avisos falsos | Pocas reglas al inicio, persistencia y ajuste con datos reales |
| Que el sistema sea una puerta de entrada | Solo lectura hasta la fase 4 y barreras independientes |
| Que los dos agentes interpreten distinto el contrato | Mismo esquema y mismos ejemplos de prueba para ambos |
