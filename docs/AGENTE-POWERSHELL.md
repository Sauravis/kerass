# Agente de diagnóstico PowerShell

Primera versión (0.1.0) del agente de KERASS, correspondiente a la **fase 1** de la [hoja de ruta](VISION.md#3-desarrollo-progresivo). Lee el estado de un equipo Windows, detecta problemas mediante reglas y guarda un informe JSON.

**Funciona solo en local:** no hay servidor, no envía el informe, no repara nada y no necesita permisos de administrador ni instalar dependencias.

| Estado | Detalle |
|---|---|
| [Pruebas automáticas](#pruebas-automáticas-finales-de-la-fase-2) | PowerShell 5.1.19041.6456, en el equipo de desarrollo: 125 correctas. PowerShell 7.6.6, en el laboratorio: 124 correctas y 1 omitida |
| Ejecución real en el [laboratorio](#validación-en-el-laboratorio-fase-2) | Windows 10 Enterprise Evaluation 22H2, con Windows PowerShell 5.1 y PowerShell 7.6.6 |
| Todavía no validado | Windows 11, [aplazado](architecture/DECISIONS.md#d-32-validación-en-windows-11-aplazada) por requisitos de hardware |
| Fase 1 | Cerrada documentalmente |
| Fase 2 | [Cerrada documentalmente](architecture/DECISIONS.md#d-33-cierre-documental-de-la-fase-2), con [limitaciones pendientes](#qué-está-validado-simulado-y-pendiente) |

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
| `network.no_internet` | Windows no detecta Internet y se esperaba tenerlo | Aviso |
| `network.gateway_unreachable` | No responde y tampoco hay Internet | Aviso |
| `dns.internal_failed` | No se resuelve ningún nombre interno | Crítico |
| `dns.external_failed` | Hay nombres internos configurados, no han fallado todos y no se resuelve ningún nombre externo | Aviso |
| `dns.resolution_failed` | No se resuelve ningún nombre y no hay nombres internos configurados | Crítico |
| `dns.name_failed` | Falla solo alguno de los internos o de los externos | Aviso |

Si el equipo está desconectado, solo se señala esa causa; los fallos de DNS e Internet son su consecuencia. Si fallan todos los nombres internos, tampoco se señalan los externos.

El **estado general** es:

- `critical`: hay algún hallazgo crítico.
- `warning`: hay algún aviso, **o algo no se pudo comprobar**.
- `ok`: todo se midió y no hay hallazgos.

En `agent/config/agent.config.json` se pueden cambiar los umbrales de disco y memoria, los servicios vigilados y su gravedad, los dominios de prueba y su tipo, si se espera acceso a Internet, el número de muestras de CPU y el límite de tiempo. Las condiciones de las reglas de red, DNS y salud del disco son fijas. Un valor no válido detiene el agente con un mensaje.

### Redes internas y aisladas

El agente no puede adivinar si una red sin Internet está aislada a propósito o averiada. Por eso se declara en la configuración:

| Campo | Valores | Si falta |
|---|---|---|
| `external_access` | `expected`: se espera Internet; `not_expected`: la red está aislada a propósito | `expected` |
| `scope`, en cada nombre de `dns_probes` | `internal`: nombre de la organización; `external`: nombre de Internet | `external` |

Los archivos de configuración anteriores siguen siendo válidos y dan el mismo resultado.

Ejemplo para una red aislada. Son solo los campos que cambian: hay que partir de una copia completa de `agent.config.json` e indicarla con `-ConfigPath`.

```json
"external_access": "not_expected",
"dns_probes": [
  { "id": "probe-1", "name": "empresa.test", "scope": "internal" },
  { "id": "probe-2", "name": "servidor.empresa.test", "scope": "internal" }
]
```

Con `not_expected`:

- **Los fallos del DNS interno se señalan igual.** También un adaptador desconectado, una puerta de enlace que no responde y los demás problemas.
- Los nombres externos se siguen consultando y aparecen en el informe, pero sus fallos no generan hallazgos ni cambian el estado general. Quitarlos evita esperas.
- No se avisa de la falta de Internet.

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

El agente ha pasado de 79 pruebas automáticas, al cerrar la fase 1, a 125, al cerrar la fase 2.

Realizadas el 23 de diciembre de 2026 en el equipo de desarrollo, al cerrar la fase 1:

| Entorno de validación | Valor |
|---|---|
| Sistema operativo | Windows 10 Pro 22H2, compilación 19045 |
| PowerShell (`PSVersion`) | 5.1.19041.6456 |
| Edición (`PSEdition`) | Desktop, es decir, Windows PowerShell, la que incluye Windows |
| Windows 11 | **No probado** |
| PowerShell 7 (edición Core) | **No probado en este equipo**, porque no está instalado |

Los resultados siguientes solo valen para ese entorno. Los del laboratorio están [más abajo](#validación-en-el-laboratorio-fase-2).

| Prueba | Resultado |
|---|---|
| Pruebas automáticas (cierre de la fase 1) | 79 de 79 superadas |
| Errores introducidos a propósito en copias temporales del código | 9 de 9 detectados por las pruebas |
| Ejecución real con la configuración original | `CORRECTO`, sin hallazgos |
| Ejecución real con el aviso de disco al 50 % | `AVISO`: detecta la unidad C: con un 23 % libre |

En la última prueba no había un problema real: se subió temporalmente el umbral para comprobar que la regla funciona. Después se restauró la configuración original (`warning: 10`, `critical: 5`).

La prueba de errores introducidos a propósito sirve para evaluar las propias pruebas: si se estropea el código y ninguna falla, no estaban vigilando bien. Se hizo a mano y no forma parte de las 79.

### Pruebas automáticas finales de la fase 2

Realizadas el 24 de diciembre de 2026:

| Entorno | PowerShell | Total | Correctas | Omitidas | Fallidas | Código de salida |
|---|---|---|---|---|---|---|
| Equipo de desarrollo, Windows 10 Pro 22H2 | 5.1.19041.6456 (Desktop) | 125 | **125** | 0 | 0 | 0 |
| Cliente del laboratorio, Windows 10 Enterprise Evaluation 22H2 | 7.6.6 (Core) | 125 | **124** | 1 | 0 | 0 |

**Por qué hay una prueba omitida.** «traduce un acceso denegado real de Windows a not_permitted» hace una consulta sobre el estado del disco que Windows deniega a un usuario sin privilegios. El disco virtual del laboratorio no admite esa consulta y responde `NotSupported`: no hay un acceso que denegar. No es un fallo del agente ni del contrato: el agente no usa esa consulta y traduce la respuesta a `not_supported`. La traducción de `AccessDenied` a `not_permitted` se comprueba en los dos entornos con un error simulado.

Una prueba omitida se cuenta aparte: no es correcta ni fallida.

### Validación en el laboratorio (fase 2)

Resultados comunicados por el responsable del proyecto, que hizo las pruebas a mano, y documentados el 24 de diciembre de 2026. Los informes reales no se guardan en el repositorio, que es público; por el mismo motivo se omiten los nombres y las direcciones del laboratorio.

#### Entorno

| Elemento | Valor |
|---|---|
| Virtualización | Hyper-V |
| Servidor: controlador de dominio y DNS | Windows Server 2025 Standard Evaluation Core |
| Cliente, unido al dominio de pruebas | Windows 10 Enterprise Evaluation 22H2 |
| Dominio de pruebas | Active Directory, con un nombre interno que no existe en Internet |
| Red | Red privada aislada, sin puerta de enlace ni Internet; el cliente usa el servidor como DNS |
| PowerShell en el cliente | Windows PowerShell 5.1 y PowerShell 7.6.6 |

#### Procedimiento

1. Copiar las carpetas `agent` y `contracts` completas al cliente. La segunda solo hace falta para las pruebas automáticas.
2. Crear una configuración propia para la [red aislada](#redes-internas-y-aisladas): `external_access` con el valor `not_expected`, como nombres internos el dominio de pruebas y el nombre completo del servidor, y el nombre externo `example.com`.
3. Ejecutar el agente con esa configuración, mediante `-ConfigPath`, en las dos versiones de PowerShell.
4. Detener el servicio DNS en el servidor con `Stop-Service DNS`. En el cliente, con PowerShell 7.6.6, vaciar la caché con `Clear-DnsClientCache`, comprobar con `Resolve-DnsName` que el dominio de pruebas ya no resuelve y ejecutar el agente.
5. Iniciar de nuevo el servicio en el servidor con `Start-Service DNS`. En el cliente, también con PowerShell 7.6.6, comprobar que el dominio de pruebas vuelve a resolver y ejecutar el agente otra vez.

Vaciar la caché es importante: sin ello, Windows podría responder de memoria y ocultar la caída.

#### Resultados

| Prueba | Resultado |
|---|---|
| Ejecución en Windows PowerShell 5.1 | Correcta: `CORRECTO`, sin hallazgos |
| Ejecución del agente actualizado en PowerShell 7.6.6 | Correcta |
| Tres ejecuciones independientes en PowerShell 7.6.6 | Código de salida `0` en las tres |
| CPU, RAM, disco, servicios y adaptador de red | Detectados correctamente |
| DNS interno: el dominio de pruebas y el nombre completo del servidor | Resuelven |
| Sin Internet y sin resolver `example.com` | No genera hallazgos, como se había configurado |
| Fallo real del DNS interno, en PowerShell 7.6.6 | Detectado: `CRÍTICO` |
| Recuperación del DNS interno, en PowerShell 7.6.6 | Detectada: `CORRECTO`, sin hallazgos |

#### Detección y recuperación del fallo DNS

En el cliente, toda la prueba se hizo con **PowerShell 7.6.6**. No se verificó la versión de PowerShell de la consola del servidor, que solo se usó para detener e iniciar el servicio.

| Momento | Servicio DNS del servidor | Dominio de pruebas en el cliente | Estado del agente | Hallazgo |
|---|---|---|---|---|
| Fallo | Detenido | No resuelve | `CRÍTICO` | «No se resuelve ningún nombre interno: posible fallo del DNS de la red (internal)» |
| Recuperación | Iniciado de nuevo | Resuelve a la dirección del servidor | `CORRECTO` | Ninguno |

El mensaje corresponde a la regla `dns.internal_failed`. El agente solo detectó el problema: el servicio se detuvo y se inició a mano.

#### Errores encontrados y corregidos

- **Falso `CRÍTICO` en una red aislada.** El agente solo consultaba nombres de Internet y daba un crítico aunque el DNS interno funcionara. Se corrigió con la decisión [D-31](architecture/DECISIONS.md#d-31-dns-interno-dns-externo-y-redes-aisladas).
- **Formato distinto de algunos porcentajes.** Un valor como `99,96` se redondeaba a `100`, pero se guardaba como decimal: la 5.1 lo escribe como `100` y la biblioteca JSON de PowerShell 7, como `100.0`. El valor era correcto; ahora se guarda como entero. Se encontró al investigar un fallo de las pruebas en PowerShell 7.6.6. Es su causa más probable, pero no se pudo confirmar porque no se conservó el mensaje de error.

La prueba real del fallo DNS y las tres ejecuciones independientes son anteriores a la segunda corrección, que solo afecta al formato de esos números. Las pruebas automáticas finales son posteriores a ambas.

### Qué está validado, simulado y pendiente

| Situación | Validado en el laboratorio | Solo simulado en las pruebas | Pendiente |
|---|---|---|---|
| Ejecución normal, en PowerShell 5.1 y 7.6.6 | Sí | – | – |
| Resolución de nombres internos | Sí | – | – |
| Red aislada: fallo del DNS externo sin hallazgos | Sí | – | – |
| Fallo total del DNS interno y recuperación | Sí, en 7.6.6 | – | Repetirlo en 5.1 |
| Fallo de solo parte de los nombres internos | No | Sí | Prueba real |
| Cliente con un servidor DNS equivocado | No | No | Prueba real |
| Disco lleno, poca memoria, servicio detenido o adaptador desconectado | No | Sí | Prueba real |
| Recopilador bloqueado | No | Sí, en 5.1 y 7.6.6 | – |
| Acceso denegado por Windows | No; el disco virtual no lo permite | Sí, y con una consulta real en el equipo de desarrollo | – |
| Windows 11 | No | No | [Aplazado](architecture/DECISIONS.md#d-32-validación-en-windows-11-aplazada) por requisitos de hardware |

«Simulado» significa que las pruebas automáticas usan datos o errores preparados: comprueban la lógica del agente, no una avería real.

Tampoco se han comparado directamente los informes de las dos versiones de PowerShell. Sí se ha comprobado que los de ambas cumplen el mismo contrato.

### Cómo repetirlas

En una consola **sin permisos de administrador**, con la versión de PowerShell que se quiera probar:

```powershell
.\agent\tests\Invoke-KerassTests.ps1
```

La primera línea del resultado indica la versión utilizada. El código de salida es `0` si ninguna prueba falla, aunque haya omitidas.

Usan Pester 3.4, incluido en Windows 10; no hay que instalar nada. Simulan averías sin tocar el equipo y ejecutan también el agente real en una carpeta temporal. Una de ellas usa una copia temporal del agente con un recopilador bloqueado.

## Limitaciones

- **Solo se ha probado en Windows 10 22H2**, en dos entornos: el equipo de desarrollo, con PowerShell 5.1, y un cliente virtual, con PowerShell 5.1 y 7.6.6. Falta Windows 11, que es la plataforma principal: su validación está aplazada. Varias averías solo se han probado [con datos simulados](#qué-está-validado-simulado-y-pendiente).
- **Es una foto de un instante.** No guarda historial ni distingue un pico de memoria de un problema continuado, por lo que puede dar algún aviso temporal. Es un comportamiento aceptado. El uso de CPU se mide, pero no genera avisos.
- **La conectividad es la opinión de Windows**, que puede equivocarse con algunos proxies o cortafuegos. No se prueba ningún sitio web.
- **DNS:** Windows puede responder desde su memoria temporal (caché) y ocultar un fallo reciente, también del DNS interno. Solo se consultan direcciones IPv4. Que un dominio resuelva no demuestra que Active Directory funcione.
- **Red aislada:** si se declara `not_expected` en un equipo que sí necesita Internet, ese fallo no se señalará. El informe no indica qué se había declarado.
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
