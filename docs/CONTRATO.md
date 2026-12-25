# Contrato del informe, versión 1.0

Un **contrato** es el acuerdo sobre la forma exacta del informe que genera el agente. Permite que quien lo escribe y quien lo lee se entiendan sin conocer el código del otro.

La definición formal es [`contracts/report.schema.json`](../contracts/report.schema.json), un **JSON Schema**: un archivo JSON que describe cómo deben ser otros archivos JSON. Este documento lo explica.

> **Situación:** el esquema está implementado y probado (bloque 2A, cerrado documentalmente), y lo aplica el [validador de `Kerass.Core`](SERVIDOR.md#kerasscore-el-validador) (bloque 2B, completado y aprobado). El servicio lo usa al [recibir informes](SERVIDOR.md#recepción-de-informes), antes de guardarlos (bloque 4C). El agente puede [enviarlos](AGENTE-POWERSHELL.md#envío-de-informes) a mano desde la entrega 9, que no cambió el contrato. Los reales siguen sin autorizarse.

## De dónde sale

El esquema describe **lo que el agente hace hoy**, no un informe ideal. Se ha obtenido de su lista de campos permitidos (`agent/src/Kerass.Report.psm1`), sus reglas (`agent/src/Kerass.Rules.psm1`) y sus pruebas. No añade límites que el agente no garantice, salvo una [discrepancia excepcional](#mejoras-pendientes) con dos caracteres.

## Estructura

Todos los campos de esta tabla son obligatorios.

| Campo | Contenido |
|---|---|
| `schema_version` | Siempre `"1.0"` |
| `report_id` | UUID aleatorio, distinto en cada informe |
| `collected_at` | Fecha y hora en UTC: `2027-01-15T09:30:00Z` |
| `overall_status` | `ok`, `warning` o `critical` |
| `agent.installation_id` | UUID de la instalación |
| `agent.version` | Versión del agente: `0.1.0` |
| `agent.runtime` | Versión de PowerShell: `powershell-5.1` |
| `system.os_name` | `windows-10`, `windows-11` o `windows-server` |
| `system.os_build` | Número de compilación de Windows |
| `checks` | Lista de comprobaciones, con una como mínimo |
| `findings` | Lista de problemas detectados; puede estar vacía |
| `agent_health` | `duration_ms`, `queued_reports` y `dropped_reports`. Los dos últimos son 0 salvo que el diagnóstico use la [cola](AGENTE-POWERSHELL.md#la-cola): cuántos informes esperaban antes de este y el total descartado |

Un **UUID** es un identificador de 32 cifras hexadecimales. `installation_id` identifica una instalación, pero **no demuestra quién envía el informe**: cualquiera podría copiarlo.

### Comprobaciones (`checks`)

Cada una tiene `id`, `target` (qué se midió) y `status` (si se pudo medir):

| `status` | Lleva | No puede llevar |
|---|---|---|
| `ok` | `values`, con las mediciones | `error_code` |
| `not_permitted`, `not_supported`, `timeout`, `error` | `error_code`, en mayúsculas | `values` |

Contenido de `values` según el `id`:

| `id` | Obligatorios | Opcionales |
|---|---|---|
| `cpu.info` | `cores`, `logical_processors`, `max_clock_mhz` | – |
| `cpu.usage` | `average_percent`, `max_percent`, `sample_count` | – |
| `memory.usage` | `total_bytes`, `available_bytes`, `used_percent` | – |
| `disk.free_space` | `total_bytes`, `free_bytes`, `free_percent` | – |
| `disk.health` | `health` | – |
| `service.state` | `state`, `start_mode` | – |
| `network.adapter` | `connected`, `valid_address`, `type` | `dhcp_enabled` |
| `network.gateway` | `present` | `reachable`, `duration_ms` |
| `network.connectivity` | `level` | – |
| `dns.resolve` | `resolved`, `outcome` | `duration_ms` |

### Campos opcionales

Son los cuatro de la tabla anterior, y **no hay más**. Que falte uno no es un error:

- `dhcp_enabled`: no existe ninguna conexión activa, o Windows no dio ese dato.
- `reachable`: no hay puerta de enlace que comprobar.
- `duration_ms` en `network.gateway`: no hay puerta de enlace o no respondió.
- `duration_ms` en `dns.resolve`: hoy siempre aparece, pero el filtro del agente permite que falte.

Un opcional se omite; nunca se escribe como `null`.

### Hallazgos (`findings`)

Cada uno tiene `rule`, `rule_version`, `target` y `severity` (`warning` o `critical`). Las reglas están en la [guía del agente](AGENTE-POWERSHELL.md#cómo-interpreta-los-resultados).

## Versiones

**Solo se acepta la 1.0.** Un informe `1.1` o `2.0` no es válido, y tampoco lo es uno 1.0 con un campo desconocido. Así, un dato no previsto, como un nombre de equipo, hace fallar las pruebas en lugar de pasar inadvertido.

El validador de `Kerass.Core` sigue el mismo criterio: **rechaza** los campos no definidos en el contrato, sin descartarlos en silencio (D-37).

Cambiar el contrato exige autorización y una versión nueva del esquema.

## Lo que el esquema no exige

Son decisiones deliberadas: el agente no lo garantiza, y exigirlo podría rechazar informes reales.

| No se exige | Motivo |
|---|---|
| Porcentajes de 100 como máximo | El agente solo comprueba que no sean negativos |
| Números enteros en las mediciones | El agente admite un decimal en cualquiera |
| Comprobaciones sin repetir | La configuración permite repetir un servicio |
| Un máximo de comprobaciones o hallazgos | El agente no lo fija. Los [límites](SERVIDOR.md#kerasscore-el-validador) son cosa del servidor |
| UUID de versión 4 en `installation_id` | El agente acepta cualquier UUID que encuentre en su archivo de identidad |
| Que `overall_status` encaje con los hallazgos | Depende de la configuración, que no viaja en el informe |

Tampoco puede detectar una fecha con buena forma pero imposible, como el 30 de febrero, ni saber si los datos son ciertos. La fecha sí la comprueba `Kerass.Core`.

## Ejemplos

Todos son ficticios.

- **Válidos:** [`contracts/examples/`](../contracts/examples), tres informes.
- **Inválidos:** [`contracts/invalid/`](../contracts/invalid), 20 informes con **un solo defecto** cada uno. El nombre lo describe: `missing-report-id.json`, `negative-number.json`.

Para añadir uno inválido hay que crear el archivo e indicar en `ReportSchemaTests.cs` dónde debe detectarse el defecto. Si se olvida, una prueba falla.

## Cómo leer el esquema

| Palabra | Significado |
|---|---|
| `required` | Campos que deben estar |
| `additionalProperties: false` | No se admite ningún otro campo |
| `enum`, `const` | Lista de valores admitidos, o un único valor |
| `pattern` | Forma que debe tener un texto |
| `$defs`, `$ref` | Definiciones con nombre y su uso en otros sitios |
| `if`, `then`, `else` | Reglas que dependen de otro campo: si `status` es `ok`, exige `values` |

Los patrones terminan en `(?![\s\S])`, que significa «y no hay nada más». El final habitual, `$`, deja pasar en .NET un salto de línea al final del texto.

## Pruebas

Se ejecutan con el [mismo comando](SERVIDOR.md#cómo-ejecutarlo) que las del servicio. Resultados del 24 de diciembre de 2026:

| Comprobación | Resultado |
|---|---|
| Pruebas automáticas del esquema | 32 de 32 correctas |
| Ejemplos inválidos | 20 de 20 rechazados en el lugar esperado |
| Defectos introducidos a propósito en copias del esquema | 9 de 9 detectados |
| Listas de campos, valores y reglas del agente frente al esquema | Sin diferencias |
| Informes con datos inventados, generados por los módulos del agente en PowerShell 5.1 | 250 de 250 válidos |
| Informes reales que ya había en el equipo de desarrollo | 3 de 3 válidos |

Las cuatro últimas filas fueron comprobaciones manuales y no se repiten con el comando. Los informes reales se leyeron en un contenedor sin red, no se enviaron a ningún servicio ni se copiaron al repositorio.

**Sin comprobar:** informes generados con PowerShell 7 y en Windows 11.

## Descripción de la API

[`contracts/openapi.json`](../contracts/openapi.json) describe las rutas del servicio en **OpenAPI 3.1**, un formato estándar que entienden personas y herramientas: qué se envía, qué puede responder y con qué códigos ([D-52](architecture/DECISIONS.md#d-52-fallos-de-la-base-de-datos-y-descripción-de-la-api)).

- **No repite el contrato del informe:** remite a `report.schema.json`.
- **Se escribe a mano y la API no la publica.** `OpenApiTests.cs` provoca cada respuesta en la API real y la compara con el documento: rutas, métodos, códigos, forma del cuerpo y cabeceras. Si uno de los dos cambia sin el otro, falla.
- **Los límites y plazos aparecen solo como texto.** Esas cifras no se comparan con el código. Tampoco se ha validado el documento con el esquema oficial de OpenAPI.

## Mejoras pendientes

Detectadas en la auditoría del 24 de diciembre de 2026. Ninguna está implementada y cada una necesita autorización.

| Mejora | Situación actual | Qué haría falta |
|---|---|---|
| **Detectar defectos adicionales en los ejemplos inválidos** | La prueba admite también errores en los niveles superiores al esperado. Un segundo defecto en la raíz, como otro campo ausente, pasaría inadvertido. Los 20 ejemplos actuales se revisaron uno a uno y solo tienen el suyo. Desde el bloque 2B, las pruebas de `Kerass.Core` exigen exactamente un error en cada uno, pero la prueba del esquema sigue igual | Exigir en `ReportSchemaTests.cs` el lugar exacto de cada error |
| **Comparar automáticamente agente y esquema** | La comparación de campos, valores y reglas fue manual. Si el agente cambiara, las pruebas del esquema no lo detectarían | Una prueba que compare las listas del agente con el esquema |
| **Unificar los caracteres de `target`** | El agente admite `K` (signo Kelvin, U+212A) e `İ` (U+0130), porque su filtro no distingue mayúsculas de minúsculas. El esquema los rechaza. Solo ocurriría con un servicio configurado con esos caracteres; se comprobó en PowerShell 5.1 con Windows en español | Que el filtro del agente distinga mayúsculas de minúsculas, lo que exige modificar `agent/` |
