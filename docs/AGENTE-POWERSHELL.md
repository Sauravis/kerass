# Agente de diagnóstico PowerShell

Primera versión (0.1.0) del agente de KERASS, correspondiente a la **fase 1** de la [hoja de ruta](VISION.md#3-desarrollo-progresivo). Lee el estado de un equipo Windows, detecta problemas mediante reglas y guarda un informe JSON.

**Funciona solo en local:** no hay servidor, no envía el informe, no repara nada y no necesita permisos de administrador ni instalar dependencias.

| Estado | Detalle |
|---|---|
| Implementado y probado | Windows 10 Pro 22H2 (compilación 19045) y PowerShell 5.1.19041.6456, edición Desktop |
| Todavía no validado | Windows 11 y PowerShell 7; se hará durante la fase 2 |
| Fase 1 | Cerrada documentalmente, con esa validación pendiente |

## Cómo ejecutarlo

Desde la carpeta del repositorio, en una consola de PowerShell normal:

```powershell
.\agent\Invoke-KerassAgent.ps1
```

Tarda unos 10 segundos. Muestra un resumen y guarda el informe en `%LOCALAPPDATA%\KERASS\reports`, fuera del repositorio para no subirlo a GitHub por accidente.

Si Windows bloquea los scripts, se puede permitir solo para esa ejecución:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\agent\Invoke-KerassAgent.ps1
```

| Parámetro | Uso |
|---|---|
| `-ConfigPath` | Usar otro archivo de configuración |
| `-DataDirectory` | Guardar la identidad y los informes en otra carpeta |

El código de salida es `0` si el agente funcionó, aunque encuentre problemas, y `1` si no pudo completar el informe.

## Cómo funciona

```mermaid
flowchart LR
    CF["Configuracion"] --> RC["Recopiladores"]
    RC --> FP["Filtro de privacidad"]
    FP --> RG["Reglas"]
    RG --> IN["Informe JSON"]
    IN --> AR[("Archivo local")]
```

| Archivo de `agent/` | Función |
|---|---|
| `Invoke-KerassAgent.ps1` | Programa principal: une los pasos |
| `config/agent.config.json` | Umbrales, servicios y dominios |
| `src/Kerass.Config.psm1` | Valida la configuración |
| `src/Kerass.Collectors.psm1` | Lee el equipo y devuelve hechos |
| `src/Kerass.Runner.psm1` | Limita el tiempo de cada recopilador |
| `src/Kerass.Rules.psm1` | Interpreta los hechos |
| `src/Kerass.Report.psm1` | Filtra los datos, crea el JSON y lo guarda |
| `src/Kerass.Console.psm1` | Muestra el resumen en pantalla |
| `tests/` | Pruebas automáticas |

Si un recopilador falla o se bloquea, los demás continúan y el informe indica qué no se pudo medir. Para automatizar el agente hay que iniciarlo con `powershell.exe -File`: así el proceso se cierra aunque algo siga bloqueado.

## Qué información recopila

| Área | Datos |
|---|---|
| CPU | Núcleos, frecuencia, uso medio y máximo de tres muestras |
| RAM | Total, disponible y porcentaje usado |
| Disco | Tamaño y espacio libre de unidades locales; salud según Windows |
| Servicios | Estado y tipo de inicio de los servicios configurados |
| Red | Tipo de adaptador, si usa DHCP, si la dirección es válida, respuesta de la puerta de enlace y conectividad según Windows |
| DNS | Si resuelve cada nombre configurado y cuánto tarda |
| Sistema | Versión y compilación de Windows |

**No incluye** el nombre del equipo ni del usuario, direcciones IP o MAC, números de serie, rutas, líneas de comandos, eventos de Windows ni credenciales. Los nombres DNS aparecen como `probe-1`, no con el dominio.

El filtro funciona con una lista de campos permitidos: lo que no está previsto se descarta.

### Actividad de red

El informe nunca sale del equipo, pero las pruebas de red generan tráfico:

- **DNS:** consulta los nombres configurados al servidor DNS del equipo. Por defecto, `example.com` y `microsoft.com`.
- **Ping:** solo a la puerta de enlace de la red local.

Para no hacer consultas DNS, se deja `"dns_probes": []` en la configuración.

## Cómo interpreta los resultados

| Regla | Condición por defecto | Gravedad |
|---|---|---|
| `disk.low_space` | Menos del 10 % libre / menos del 5 % | Aviso / crítico |
| `disk.unhealthy` | Windows indica aviso / fallo | Aviso / crítico |
| `memory.low_available` | Menos del 10 % disponible / menos del 5 % | Aviso / crítico |
| `service.stopped` | Servicio automático que no está en ejecución | Aviso |
| `network.disconnected` | Sin conexión o sin dirección válida | Crítico |
| `network.no_internet` | Windows no detecta Internet | Aviso |
| `network.gateway_unreachable` | No responde y tampoco hay Internet | Aviso |
| `dns.resolution_failed` | No se resuelve ningún nombre | Crítico |
| `dns.name_failed` | Falla solo alguno | Aviso |

Si el equipo está desconectado, solo se señala esa causa; los fallos de DNS e Internet son su consecuencia.

El **estado general** es:

- `critical`: hay algún hallazgo crítico.
- `warning`: hay algún aviso, **o algo no se pudo comprobar**.
- `ok`: todo se midió y no hay hallazgos.

En `agent/config/agent.config.json` se pueden cambiar los umbrales de disco y memoria, los servicios vigilados y su gravedad, los dominios de prueba, el número de muestras de CPU y el límite de tiempo. Las condiciones de las reglas de red, DNS y salud del disco son fijas. Un valor no válido detiene el agente con un mensaje.

## Cómo se genera el JSON

Sigue el [contrato de datos](architecture/OVERVIEW.md#contrato-de-datos). Hay informes ficticios en [`contracts/examples`](../contracts/examples):

- `report-ok.json`: equipo sano.
- `report-problems.json`: varios problemas.
- `report-collection-errors.json`: comprobaciones que no se pudieron hacer.

Los tres indican `windows-11` como sistema, pero sus datos son inventados: **no proceden de una ejecución en Windows 11 ni demuestran que el agente funcione allí**.

Cada comprobación tiene un `status` que indica si se pudo **medir**. Un nombre DNS que no resuelve tiene `status: ok` y `resolved: false`: la medición fue correcta y el resultado, malo.

Hay dos identificadores aleatorios. `report_id` cambia en cada informe; `installation_id` se crea la primera vez y se guarda en `installation.json`. Si ese archivo se daña, el agente se detiene en lugar de inventar otra identidad.

## Pruebas

### Resultados

Realizadas el 23 de diciembre de 2026 en un único equipo:

| Entorno de validación | Valor |
|---|---|
| Sistema operativo | Windows 10 Pro 22H2, compilación 19045 |
| PowerShell (`PSVersion`) | 5.1.19041.6456 |
| Edición (`PSEdition`) | Desktop, es decir, Windows PowerShell, la que incluye Windows |
| Windows 11 | **No probado** |
| PowerShell 7 (edición Core) | **No probado**; no está instalado en el equipo |

Los resultados siguientes solo valen para ese entorno.

| Prueba | Resultado |
|---|---|
| Pruebas automáticas | 79 de 79 superadas |
| Errores introducidos a propósito en copias temporales del código | 9 de 9 detectados por las pruebas |
| Ejecución real con la configuración original | `CORRECTO`, sin hallazgos |
| Ejecución real con el aviso de disco al 50 % | `AVISO`: detecta la unidad C: con un 23 % libre |

En la última prueba no había un problema real: se subió temporalmente el umbral para comprobar que la regla funciona. Después se restauró la configuración original (`warning: 10`, `critical: 5`).

La prueba de errores introducidos a propósito sirve para evaluar las propias pruebas: si se estropea el código y ninguna falla, no estaban vigilando bien. Se hizo a mano y no forma parte de las 79.

### Cómo repetirlas

```powershell
.\agent\tests\Invoke-KerassTests.ps1
```

Usan Pester 3.4, incluido en Windows 10; no hay que instalar nada. Simulan averías sin tocar el equipo y ejecutan también el agente real en una carpeta temporal. Una de ellas usa una copia temporal del agente con un recopilador bloqueado.

## Limitaciones

- **Solo se ha probado en un equipo** con Windows 10 Pro 22H2 (compilación 19045) y PowerShell 5.1.19041.6456, edición Desktop. Faltan Windows 11, que es la plataforma principal, y PowerShell 7. El código está escrito para ser compatible con ambos, pero no se ha comprobado; se validará durante la fase 2.
- **Es una foto de un instante.** No guarda historial ni distingue un pico de memoria de un problema continuado, por lo que puede dar algún aviso temporal. Es un comportamiento aceptado. El uso de CPU se mide, pero no genera avisos.
- **La conectividad es la opinión de Windows**, que puede equivocarse con algunos proxies o cortafuegos. No se prueba ningún sitio web.
- **DNS:** Windows puede responder desde su memoria temporal (caché) y ocultar un fallo reciente. Solo se consultan direcciones IPv4.
- **Red:** se analiza una sola conexión, la principal. Una VPN puede cambiar el resultado.
- **Los informes se acumulan:** esta versión no borra los antiguos.
- **Se ejecuta a mano:** no hay tarea programada.
- **No hay comunicación con un servidor central** ni cola de envío.
- **No crea tickets en LEVIAIR** ni en otra plataforma.
- **No ejecuta reparaciones:** solo informa.
- No hay todavía un JSON Schema, el archivo que define el formato exacto. Se creará en la fase 3; mientras tanto, el contrato se comprueba con las pruebas del agente.

## Diferencias con el diseño

Los [documentos de arquitectura](architecture/OVERVIEW.md) se escribieron antes que el agente. Las cuatro diferencias están [resueltas](architecture/DECISIONS.md#diferencias-entre-el-diseño-y-la-implementación):

| Tema | Diseño original | Implementación | Decisión |
|---|---|---|---|
| Memoria baja | Sin avisos hasta tener servidor e historial | Avisa con una sola medición | Se mantiene |
| Salida a Internet | Prueba HTTPS propia | Conectividad que indica Windows | Se mantiene |
| Estado general | No figuraba en el contrato | Campo `overall_status` | Forma parte del formato |
| Validación del contrato | JSON Schema común | Pruebas del agente | El esquema se creará en la fase 3 |
