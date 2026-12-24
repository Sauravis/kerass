# Tecnologías de KERASS

> **Estado: están en uso PowerShell, en el agente de la fase 1, y ASP.NET Core con .NET 10, PostgreSQL 18 y Docker Compose, en el [servicio central](../SERVIDOR.md)** (entregas 1 a 3 de la fase 3A). El agente se ha probado en Windows 10 con PowerShell 5.1 y 7.6.6. La validación en Windows 11 está aplazada (D-32). El [laboratorio de la fase 2](#laboratorio-virtual-fase-2) usa Hyper-V. Las demás tecnologías son diseño futuro. Están **aprobados** el agente en dos etapas (D-03), la compatibilidad con PowerShell 5.1 y 7 (D-04), los sistemas operativos (D-17), .NET 10 (D-06), PostgreSQL 18 (D-07), Docker Compose (D-15) y el SDK de .NET en contenedor (D-35). La compatibilidad básica de .NET 10 con PostgreSQL 18 está [comprobada en este equipo](PHASE-3.md#prueba-en-marcha-de-net-10-y-postgresql-18). El acceso a los datos usa `Npgsql` y SQL propio, sin Entity Framework Core (D-42). El resto son recomendaciones sin aprobar. No se ha instalado .NET en Windows. Versiones y fechas de soporte consultadas el 23 y el 24 de diciembre de 2026.

## 1. Resumen

| Área | Elección | Estado | Alternativa principal |
|---|---|---|---|
| Agente de diagnóstico, desde la fase 1 | PowerShell, compatible con 5.1 y 7 | **Aprobado** | C#/.NET desde el principio |
| Agente con ejecución controlada, fase 4 | C#/.NET, versión por decidir | **Aprobado** | Go |
| Sistema operativo | Windows 11; Windows 10 22H2 heredado y limitado | **Aprobado** | – |
| Formato de informes | JSON versionado | **Aprobado** | Protobuf |
| Backend | ASP.NET Core sobre .NET 10 LTS | **Aprobado**; en uso en el esqueleto del servicio | Python con FastAPI |
| Base de datos | PostgreSQL 18 | **Aprobado**; compatibilidad básica comprobada, sin usar todavía | MySQL 8.4 |
| Cola de trabajos | Tabla en PostgreSQL | Recomendado, solo si hace falta (D-01) | RabbitMQ o Redis |
| Panel | React, TypeScript y Vite | Recomendado | Blazor |
| Proxy y TLS | Ninguno en desarrollo: HTTPS directo en la API | **Aprobado** (D-43); [en uso](../SERVIDOR.md#https) | Caddy, Nginx |
| Entorno local | Docker Compose, con el agente fuera de Docker | **Aprobado**; en uso para la API y sus pruebas | Todo instalado en Windows |

Criterios usados, por orden: seguridad, adecuación al problema, valor de aprendizaje según la visión, facilidad de mantenimiento por una persona y consumo de recursos.

## 2. Agente de Windows

| Criterio | PowerShell | C#/.NET | Go | Python |
|---|---|---|---|---|
| Acceso a CIM, eventos y servicios | Excelente e inmediato | Excelente | Bueno, con más trabajo | Bueno, con paquetes externos |
| Funcionar como servicio | No de forma nativa | Nativo | Bueno | Forzado |
| Distribución | Scripts; ya viene en Windows | Ejecutable autocontenido o runtime | Un ejecutable pequeño | Hay que empaquetar el intérprete |
| Resistencia a manipulación | Baja: texto editable | Media: binario firmado | Media | Baja |
| Pruebas | Pester | xUnit y tipado estático | Integradas | pytest |
| Aprendizaje de administración Windows | **Máximo** | Alto | Medio | Bajo |

Rust y C++ ofrecen control y poco consumo, pero su dificultad no se justifica aquí. Herramientas existentes como osquery, Telegraf o el agente de Zabbix resolverían la recopilación, pero eliminarían la parte del proyecto en la que más se aprende. Sirven como referencia.

### Decisión aprobada: dos etapas

1. **PowerShell desde la fase 1.** Es lo que indica la visión, permite validar qué datos son útiles y enseña administración de Windows.
2. **C#/.NET en la fase 4**, antes de ejecutar cualquier reparación. Un componente con privilegios necesita ser un servicio real, con tipos estrictos y binarios firmados.

El coste es reescribir los recopiladores. Se limita porque el [contrato JSON](OVERVIEW.md#contrato-de-datos), los casos de prueba y las reglas se conservan. La versión concreta de .NET para este agente se elegirá antes de la fase 4.

### Decisión aprobada: PowerShell 5.1 y 7

- Windows PowerShell 5.1 está **en desuso, pero con soporte**. Windows 11 26H2 y Windows Server 2025 son las últimas versiones que lo incluyen activado por defecto, según el [aviso de Microsoft](https://support.microsoft.com/en-us/servicing/os/windows/docs/2026/11/kb5137172-windows-powershell-5-1-deprecation).
- [PowerShell 7 vendrá incluido](https://devblogs.microsoft.com/powershell/powershell-7-coming-to-windows/) a partir de la siguiente versión de Windows.
- PowerShell 7.6 LTS tiene [soporte hasta el 14 de noviembre de 2028](https://learn.microsoft.com/en-us/powershell/scripting/install/powershell-support-lifecycle?view=powershell-7.6).

El código está escrito para ser **compatible con ambas**, y el agente se ha ejecutado en la 5.1 y la 7.6.6, sobre Windows 10 ([resultados](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2)). Las [pruebas automáticas](../AGENTE-POWERSHELL.md#pruebas-automáticas-finales-de-la-fase-2) se han ejecutado en ambas, sin fallos. Las diferencias que hay que cuidar están en [AGENT.md](AGENT.md#diferencias-entre-powershell-51-y-7).

### Decisión aprobada: sistemas operativos

- **Windows 11** es la plataforma principal.
- **Windows 10 22H2** es compatibilidad heredada y limitada, **no recomendada**. Su soporte general terminó el 14 de octubre de 2025. Las actualizaciones de seguridad extendidas, para quien se acoja a ellas, llegan al [12 de octubre de 2027 para particulares](https://www.microsoft.com/en-us/windows/extended-security-updates) y al [10 de octubre de 2028 para empresas](https://learn.microsoft.com/en-us/lifecycle/faq/extended-security-updates).

## 3. Backend

| Criterio | ASP.NET Core | FastAPI (Python) | Slim (PHP) | NestJS (Node) |
|---|---|---|---|---|
| Autenticación y autorización incluidas | **Muy completas** | Básicas | Mínimas | Mediante módulos |
| Procesos en segundo plano | Integrados | Con herramienta externa | Proceso propio | Con librería |
| Comparte lenguaje con el agente futuro | **Sí** | No | No | No |
| Comparte lenguaje con el panel | No | No | No | **Sí** |
| Velocidad inicial | Media | **Alta** | Alta si ya lo conoces por LEVIAIR | Media |
| Ecosistema de IA | Bueno | **El mejor** | Limitado | Bueno |
| Curva de aprendizaje | Alta | Baja | Baja | Media |

**Decisión aprobada (D-06): ASP.NET Core con .NET 10 LTS.** Un único lenguaje cubriría servidor y agente definitivo, con contratos compartidos y mucha seguridad ya resuelta por el framework. Es muy habitual en entornos empresariales con Windows y amplía lo practicado en LEVIAIR, que usa PHP.

**Inconvenientes:** es la opción con más conceptos nuevos y el SDK se usará en contenedor, porque Windows 10 Pro 22H2 no figura entre los sistemas admitidos (D-35). Si la prioridad fuera tener resultados cuanto antes, FastAPI sería mejor elección. La IA no decide, porque se consume mediante una API desde cualquier lenguaje.

.NET 10 tiene [soporte hasta noviembre de 2028](https://dotnet.microsoft.com/en-us/platform/support/policy/dotnet-core). .NET 11 es más reciente, pero de soporte más corto (STS).

**Por qué no microservicios:** añadirían red, despliegues y fallos parciales entre piezas que hoy mantiene una persona. El monolito modular conserva los límites internos sin ese coste.

## 4. Base de datos

| Criterio | PostgreSQL | MySQL 8.4 | SQL Server | SQLite | TimescaleDB o InfluxDB |
|---|---|---|---|---|---|
| Datos relacionales | Excelente | Excelente | Excelente | Bueno | Timescale sí, Influx no |
| Consultar JSON | **Excelente (JSONB)** | Bueno | Bueno | Básico | Variable |
| Aislamiento por filas (RLS) | **Sí** | No nativo | Sí | No | Timescale, el de PostgreSQL |
| Series temporales | Suficiente con particiones | Suficiente | Suficiente | Limitado | **Especializado** |
| Consumo local | Bajo | Medio | Alto | Mínimo | Medio |
| Licencia | Libre | Libre (GPL) | Comercial, con ediciones gratuitas | Dominio público | Varía por edición |

**Decisión aprobada (D-07): PostgreSQL 18.** Reúne tablas relacionales, JSONB para informes, particiones para la retención y seguridad por filas para separar organizaciones. Tiene [soporte hasta noviembre de 2030](https://www.postgresql.org/support/versioning/). La versión 19 aparece publicada en noviembre de 2026; no se necesita ninguna de sus novedades y conviene dejarla madurar.

MySQL es viable y ya lo conoces por LEVIAIR, pero obligaría a confiar el aislamiento únicamente al código. KERASS tendría siempre su propia base de datos, sin compartir la de LEVIAIR.

### Cola de trabajos

No forma parte del bloque 3A: solo se añadirá si aparece una necesidad concreta (D-01).

Una tabla de PostgreSQL con `FOR UPDATE SKIP LOCKED` permite que varios workers tomen trabajos sin repetirlos. Guardar el informe, su trabajo y el [registro de recepción](OVERVIEW.md#protección-frente-a-duplicados) en una misma transacción evita perder datos o duplicarlos. RabbitMQ o Redis añadirían un servicio sin necesidad demostrada.

## 5. Panel web

| Opción | A favor | En contra |
|---|---|---|
| **React, TypeScript y Vite** (recomendado) | Ya se usa en LEVIAIR; gran ecosistema para tablas y gráficas | Segundo lenguaje junto a C# |
| Blazor | Todo en C# | Otro modelo que aprender, menos ecosistema |
| Páginas renderizadas en servidor | La más simple | Menos cómoda para vistas interactivas |
| Grafana | Gráficas inmediatas | No cubre incidencias ni aprobaciones |

La carga de aprendizaje ya se concentra en C# y PostgreSQL, así que conviene reutilizar aquí lo conocido. El panel se serviría desde el mismo origen que la API, con sesión en cookie.

El estado se actualizaría consultando cada 30 segundos: los datos llegan cada 5 minutos, por lo que WebSocket no aportaría nada apreciable.

## 6. Entorno de desarrollo local

### Punto de partida

Equipo de desarrollo con Windows 10, 16 GB de RAM y almacenamiento limitado. Dispone de Windows PowerShell 5.1 y Docker Desktop con WSL; no tiene instalados el SDK de .NET, que se usa en contenedor, ni PowerShell 7. El entorno exacto de las pruebas está en la [guía del agente](../AGENTE-POWERSHELL.md#resultados).

**Este equipo usa la plataforma heredada, no la principal.** Sirve para desarrollar, pero no para dar por validado Windows 11.

### Distribución

```mermaid
flowchart TB
    subgraph WIN["Windows, sin Docker"]
        AG["Agente"]
        SIM["Simulador de informes"]
        NAV["Navegador"]
    end
    subgraph DOC["Docker Compose"]
        API["API"] --> DB[("PostgreSQL")]
        WK["Worker"] --> DB
    end
    AG --> API
    SIM --> API
    NAV --> API
```

El agente se ejecuta en Windows porque dentro de un contenedor describiría el contenedor, no el equipo.

| Servicio | Límite de memoria propuesto |
|---|---|
| PostgreSQL | 512 MB |
| API | 512 MB |
| Worker | 256 MB |
| Servidor de desarrollo de Vite | 512 MB |
| **Total** | **Unos 1,8 GB**, más Docker/WSL |

Son estimaciones que habrá que medir con el servicio completo. El esqueleto de la API, que casi no hace nada, usa 21,5 MB en reposo, con un límite de 256 MB. El bloque 3A no incluye el worker ni el panel. En disco, reservar unos 10 GB para imágenes, SDK y datos sería prudente.

Medidas para este equipo:

- Limitar la memoria de WSL y no tener LEVIAIR en marcha salvo al probar la integración.
- Usar puertos distintos de los de LEVIAIR (8080, 8025 y 3307) y publicar solo en `127.0.0.1`.
- Limitar el tamaño de los registros de los contenedores.
- **La fase 1 no usa Docker:** el agente PowerShell escribe su informe en un archivo.

### Laboratorio virtual (fase 2)

Montado y utilizado para validar el agente; la fase está cerrada documentalmente (D-33). Reúne Windows Server, Active Directory y un equipo cliente en máquinas virtuales. Active Directory es el servicio de Windows que gestiona de forma centralizada los usuarios y equipos de una organización.

| Elemento | Elección |
|---|---|
| Virtualización | Hyper-V |
| Servidor | Windows Server 2025 Standard Evaluation Core, sin escritorio |
| Cliente | Windows 10 Enterprise Evaluation 22H2; Windows 11 está aplazado (D-32) |
| Red | Privada, sin conexión con el equipo anfitrión ni con Internet |

Las ediciones de evaluación caducan, así que el laboratorio es temporal. El entorno exacto, el procedimiento y los resultados están en la [guía del agente](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2).

### Cómo probar sin laboratorio

Son opciones complementarias. La validación en Windows 11 está aplazada hasta disponer de hardware compatible (D-32); estas opciones no la sustituyen sin una nueva decisión.

| Necesidad | Solución | Limitación |
|---|---|---|
| Muchos equipos | Simulador que envía informes de ejemplo | No prueba la recopilación real |
| Averías | Informes grabados: disco lleno, DNS caído, servicio detenido | Son datos preparados |
| Recopilación real en Windows 10 | Tu propio equipo, solo lectura | Es la plataforma heredada |
| Windows 11, pruebas automáticas | Ejecutor [`windows-11-arm`](https://docs.github.com/en/actions/reference/runners/github-hosted-runners) de GitHub Actions, gratuito en repositorios públicos | Procesador ARM y equipo virtual: no representa del todo un PC habitual |
| Windows 11, comprobación manual | Un equipo prestado o una máquina virtual temporal | La máquina virtual ocupa decenas de GB y varios GB de RAM |
| PowerShell 5.1 y 7 | GitHub Actions, ejecutando las pruebas con cada versión | Hay que confirmar las versiones instaladas en cada ejecutor |
| Instalación y reparaciones | Windows Sandbox, y una VM Hyper-V si hace falta reiniciar | Una VM ocupa decenas de GB |

Las reparaciones de la fase 4 **nunca se probarían primero en el equipo de trabajo**.

Más adelante, un servidor Linux pequeño o una máquina virtual podría ejecutar el mismo Compose. Proxmox sería opcional.

### Pruebas previstas

- **Agente:** Pester, con las llamadas al sistema simuladas, en PowerShell 5.1 y 7. Ya se hace en ambas.
- **Privacidad:** el informe no contiene campos fuera de la lista permitida.
- **Fallos:** sin red, respuesta perdida, archivo dañado, proceso interrumpido e informe repetido.
- **Reglas:** tablas de entradas y resultados esperados.
- **Backend:** xUnit y pruebas de integración contra PostgreSQL real.
- **Contrato:** los mismos informes de ejemplo para el agente PowerShell, el agente C# y el servidor.
- **Aislamiento:** intentos de acceso entre organizaciones que deben fallar.

### Estructura de repositorio prevista

Orientativa. `server/` y `deploy/` ya existen con el [contenido de la entrega 1](../SERVIDOR.md#cómo-está-organizado); `web/` no se ha creado:

```text
kerass/
├── agent/       Agente PowerShell y, después, .NET
├── server/      API, worker y módulos
├── web/         Panel
├── contracts/   OpenAPI, JSON Schema e informes de ejemplo
├── deploy/      Docker Compose, certificado y base de datos
└── docs/
```

## 7. Por comprobar

La compatibilidad básica de .NET 10 y PostgreSQL 18 ya está comprobada: compilar, conectar, guardar y leer JSON, y conservar los datos ([resultados](PHASE-3.md#prueba-en-marcha-de-net-10-y-postgresql-18)). La entrega 1 comprobó además una API mínima iniciada con Docker Compose ([resultados](../SERVIDOR.md#resultados)). Falta:

- **.NET 10:** la memoria consumida por el servicio cuando reciba y guarde informes.
- **.NET 10 en Windows 10 22H2:** la [lista oficial](https://github.com/dotnet/core/blob/main/release-notes/10.0/supported-os.md) no incluye la edición Pro. No afecta al servidor en contenedores; habrá que tenerlo en cuenta para el agente de la fase 4.
- **PostgreSQL 18:** carga estimada, aislamiento entre organizaciones y control de duplicados, con datos simulados.
- **Docker Compose:** arrancar juntos la API, PostgreSQL y el proxy. Solo se ha probado con la API y sus pruebas.
- **Windows 11:** comportamiento del agente, cuando haya hardware compatible (D-32).
- **Consumo real** de la pila una vez exista.
