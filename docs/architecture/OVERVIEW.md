# Arquitectura de KERASS: visión general

> **Estado: diseño del sistema completo.** De todo lo descrito, solo están implementados **la primera versión del agente local (fase 1), el esqueleto del servicio central (entrega 1 de la fase 3A), el [contrato JSON Schema](../CONTRATO.md) (bloque 2A) y su [validador](../SERVIDOR.md#kerasscore-el-validador) (bloque 2B) la [base de datos](../SERVIDOR.md#base-de-datos) con aislamiento (entrega 3), y el [HTTPS](../SERVIDOR.md#https) de la API (bloque 4A), la [identidad de los equipos](../SERVIDOR.md#identidad-de-los-equipos) (bloque 4B) y el [alta con recepción guardada](../SERVIDOR.md#alta-de-un-equipo) (bloque 4C), la [consulta de esos informes](../SERVIDOR.md#consultar-el-estado-y-los-informes) desde la herramienta de administración (entrega 5), la [descripción OpenAPI](../CONTRATO.md#descripción-de-la-api) de sus rutas (entrega 6) y las [incidencias con tickets](../SERVIDOR.md#incidencias) hacia un LEVIAIR simulado (bloque 3B.1) y hacia una [copia aislada](../PRUEBA-LEVIAIR.md) de su código (bloque 3B.2), y su [conexión con el LEVIAIR real](../INTEGRACION-LEVIAIR.md) (bloque 3B.3), probada con un único ticket ficticio y en pausa**. El agente se ha probado solo en Windows 10, con PowerShell 5.1 y 7.6.6; la validación en Windows 11 está aplazada (D-32). El servicio identifica equipos y guarda sus informes, **probado solo con datos ficticios**. El agente puede [darse de alta](../AGENTE-POWERSHELL.md#alta-en-el-servicio-central) (bloque 4D) y [enviar informes](../AGENTE-POWERSHELL.md#envío-de-informes) a mano (entrega 9), [validado contra el servicio real](../AGENTE-POWERSHELL.md#validación-contra-el-kerass-real) en PowerShell 5.1 con un informe ficticio. Los informes reales siguen sin autorizarse. Lo que existe se describe en la [guía del agente](../AGENTE-POWERSHELL.md) y en la [guía del servicio](../SERVIDOR.md). Están **aprobadas** las decisiones sobre el agente (D-03, D-04, D-17 a D-19, D-24 a D-28 y D-31 a D-33), los requisitos R-1 a R-7 y, para la fase 3, el monolito modular (D-01), .NET 10 (D-06), PostgreSQL 18 (D-07), Docker Compose (D-15) y D-34 a D-52. La compatibilidad básica de .NET 10 y PostgreSQL 18 está [comprobada en el equipo de desarrollo](PHASE-3.md#prueba-en-marcha-de-net-10-y-postgresql-18). El resto de la arquitectura es una **recomendación**. Las cifras son valores iniciales que habrá que ajustar con mediciones.

La referencia funcional es la [visión del proyecto](../VISION.md). Este documento explica cómo se organizaría el sistema. Los detalles están en:

| Documento | Contenido |
|---|---|
| [TECHNOLOGY-STACK.md](TECHNOLOGY-STACK.md) | Comparación de tecnologías, entorno local y consumo |
| [AGENT.md](AGENT.md) | Agente de Windows: datos, permisos y evolución |
| [SECURITY.md](SECURITY.md) | Límites de confianza, credenciales, auditoría y actualizaciones |
| [DECISIONS.md](DECISIONS.md) | Qué está aprobado, qué es recomendación y qué queda pendiente |
| [PHASE-3.md](PHASE-3.md) | Propuesta de diseño y entregas de la fase 3 |

## 1. Resumen

KERASS sería un **monolito modular** con agentes que siempre inician la comunicación. Este es el diseño del sistema completo; el bloque 3A empieza [sin worker ni cola](PHASE-3.md#diferencias-con-el-diseño-preparatorio), que solo se añadirán si hacen falta (D-01):

- Un **agente** en cada equipo recopila datos y los envía por HTTPS.
- Un **servidor central**, con una sola base de código y dos procesos (API y worker), valida, almacena y analiza.
- **PostgreSQL** guarda los datos y hace también de cola de trabajos.
- Un **panel web** consulta la misma API.
- Los **adaptadores** conectan con plataformas ITSM y, más adelante, con un proveedor de IA.

Tres principios ordenan el diseño:

1. **Observar, recomendar y ejecutar son capacidades separadas**, con permisos y componentes distintos.
2. **El servidor no confía en lo que dice un agente, y el agente no ejecuta cualquier cosa que diga el servidor.**
3. **No saber no equivale a estar bien.** Una comprobación que no se pudo hacer se muestra como tal, nunca como correcta.

### Qué está decidido

| Aprobado | Recomendado, sin aprobar |
|---|---|
| Agente PowerShell para recopilar y diagnosticar; C#/.NET para la ejecución controlada | Worker y cola de trabajos, cuando hagan falta |
| Compatibilidad con PowerShell 5.1 y 7 (probada en la 5.1 y la 7.6.6) | Caddy como proxy, descartado por ahora (D-43) |
| Windows 11 principal (validación aplazada, D-32); Windows 10 22H2 heredado y limitado | Particiones y el modelo de datos que no cubre D-42 |
| Servidor: monolito modular, ASP.NET Core con .NET 10, PostgreSQL 18 y Docker Compose | Credencial por agente y forma del alta |
| Primera versión: CPU, RAM, disco, servicios, conectividad y DNS | Panel en React y TypeScript |
| Sin nombres de usuario, líneas de comandos ni contenido de eventos | Intervalos, umbrales y retenciones |
| Contrato común, identidad estable, reintentos, control de duplicados y límites de las reparaciones | La forma concreta de cumplir esos requisitos |

## 2. Componentes

```mermaid
flowchart LR
    subgraph PC["Equipo Windows"]
        AG["Agente de diagnostico<br/>privilegios minimos"]
        BUF[("Cola local limitada")]
        EX["Ejecutor de acciones<br/>FASE 4, separado"]
        AG --- BUF
        AG -.->|"orden firmada"| EX
    end

    subgraph SRV["Servidor central"]
        PX["Proxy inverso<br/>TLS"]
        API["API"]
        WK["Worker"]
        DB[("PostgreSQL<br/>datos y cola")]
        PX --> API
        API --> DB
        WK --> DB
    end

    UI["Panel web"]
    ITSM["Plataforma ITSM<br/>LEVIAIR u otra, FASE 3"]
    IA["Proveedor de IA<br/>FASE 5"]

    AG -->|"HTTPS saliente"| PX
    UI -->|"HTTPS"| PX
    WK -.->|"adaptador"| ITSM
    WK -.->|"adaptador"| IA
```

Las líneas discontinuas son conexiones de las fases 3, 4 y 5. La fase 3 incluirá un servicio central mínimo, cuya [propuesta de diseño](PHASE-3.md) concreta y reduce lo que sigue, que es material preparatorio. El panel no tiene fase asignada. Hoy existen el agente y el servicio central. Se comunican para el alta y para el envío de informes, **siempre a petición de una persona** y, por ahora, solo con informes ficticios.

| Componente | Responsabilidad | Lo que no hace |
|---|---|---|
| **Agente** | Recopilar, aplicar reglas simples, guardar temporalmente y enviar | Abrir puertos, abrir incidencias, reparar, ejecutar comandos del servidor |
| **Ejecutor** (fase 4) | Verificar y ejecutar acciones del catálogo | Comunicarse por red, aceptar comandos libres |
| **API** | Autenticar, validar, guardar y servir consultas | Análisis pesado durante una petición |
| **Worker** | Diagnóstico, incidencias, envíos a ITSM, retención de datos | Atender peticiones externas |
| **PostgreSQL** | Datos, cola y auditoría | Ser accesible desde los equipos o el navegador |
| **Panel** | Consulta, gestión de incidencias y aprobaciones | Hablar directamente con agentes o base de datos |

### Módulos del servidor

El monolito se divide en módulos con límites claros: `Dispositivos`, `Ingesta`, `Diagnóstico`, `Incidencias`, `Acciones`, `Integraciones`, `Identidad` y `Auditoría`. Cada uno es dueño de sus tablas y los demás lo usan a través de su interfaz. Así se podría separar uno en el futuro sin pagar ahora el coste de los microservicios.

## 3. Comunicación entre agentes y servidor

| Modelo | Ventajas | Inconvenientes |
|---|---|---|
| **Agente envía por HTTPS** (recomendado) | Atraviesa NAT y cortafuegos, no abre puertos y funciona con equipos portátiles | Las órdenes no son instantáneas |
| Servidor consulta por WinRM/SSH | Sin agente propio | Puertos de entrada en cada equipo y credenciales con mucho poder en el servidor |
| WebSocket o gRPC permanente | Órdenes casi inmediatas | Conexiones que mantener, reconexión y proxies más complejos |
| Broker MQTT | Muy eficiente a gran escala | Otro servicio que operar y proteger |

La propuesta es que el agente envíe un informe cada 5 minutos, con una pequeña variación aleatoria para que no coincidan todos. La respuesta puede indicar que hay configuración nueva. Para las acciones de la fase 4, el agente preguntaría si tiene órdenes pendientes cada 60 segundos. Una reparación aprobada por una persona puede esperar un minuto.

### Contrato de la API

Rutas orientativas, bajo `/api/v1`:

| Ruta | Quién la usa | Función |
|---|---|---|
| `POST /agent/enroll` | Agente nuevo | Canjear un token de alta por una identidad |
| `POST /agent/reports` | Agente | Enviar un informe |
| `GET /agent/config` | Agente | Obtener intervalos y umbrales (datos, nunca código) |
| `GET /agent/actions` | Agente (fase 4) | Recoger órdenes autorizadas |
| `POST /agent/actions/{id}/result` | Agente (fase 4) | Comunicar el resultado |
| `/devices`, `/incidents`, `/diagnoses`, `/action-requests` | Panel | Consulta y gestión |

El formato del informe se define en el [contrato de datos](#contrato-de-datos). Es la frontera estable: el agente puede cambiar de tecnología sin cambiar el servidor.

## 4. Recorrido de los datos

```mermaid
sequenceDiagram
    participant A as Agente
    participant P as API
    participant D as PostgreSQL
    participant W as Worker
    participant U as Panel

    A->>A: Recopila, aplica reglas simples y guarda en cola local
    A->>P: Envia informe con report_id
    P->>P: Autentica, limita tamano y valida esquema
    P->>D: Registra report_id, informe y trabajo en una transaccion
    alt Primera vez
        D-->>P: Guardado
    else Ya recibido con el mismo contenido
        D-->>P: Ya existe, no se guarda otra vez
    end
    P-->>A: 202 aceptado en ambos casos
    A->>A: Borra el informe de la cola local
    W->>D: Toma el trabajo
    W->>W: Normaliza, evalua reglas y diagnostica
    W->>D: Guarda metricas, diagnostico e incidencia
    U->>P: Consulta el estado
    P->>D: Lee filtrando por organizacion
    P-->>U: Estado, antiguedad del dato y alertas
```

1. **Recopilar.** Cada comprobación tiene un límite de tiempo propio. Si una se bloquea, las demás continúan.
2. **Guardar en local.** Si no hay red, el informe espera en una cola limitada (propuesta: 24 horas o 50 MB). Al llenarse se descartan los más antiguos y se deja constancia.
3. **Enviar.** Si falla, los [reintentos](AGENT.md#reintentos) esperan cada vez más: 5, 10, 20 y 30 minutos como máximo, con variación aleatoria.
4. **Recibir.** La identidad del equipo sale de la credencial, **no del contenido del informe**.
5. **Validar.** Se comprueban el tamaño (propuesta: 256 KB, también tras descomprimir), la versión del esquema, los tipos y los rangos.
6. **Almacenar.** Si el informe ya se había recibido, se responde correctamente sin guardarlo otra vez.
7. **Procesar.** El worker extrae métricas, evalúa reglas y actualiza las incidencias. Un informe atrasado completa el historial, pero no sustituye a un estado más reciente ni abre una incidencia por algo ya resuelto.
8. **Consultar.** El panel muestra siempre cuándo se obtuvo el dato.

### Contrato de datos

Un contrato es el acuerdo sobre la forma exacta del informe. Que sea **versionado y común para los agentes PowerShell y C#** está aprobado (R-1). Los campos concretos son una recomendación.

El campo `overall_status` (`ok`, `warning` o `critical`) resume el estado general y [forma parte del formato actual](DECISIONS.md#d-26-campo-overall_status). El agente ya genera informes con esta estructura.

```mermaid
classDiagram
    class Informe {
        schema_version
        report_id
        collected_at
        overall_status
    }
    class Agente {
        installation_id
        version
        runtime
    }
    class Sistema {
        os_name
        os_build
    }
    class Comprobacion {
        id
        target
        status
        error_code
        values
    }
    class Hallazgo {
        rule
        rule_version
        target
        severity
    }
    class SaludAgente {
        duration_ms
        queued_reports
        dropped_reports
    }
    Informe *-- Agente
    Informe *-- Sistema
    Informe *-- SaludAgente
    Informe *-- "1..*" Comprobacion
    Informe *-- "0..*" Hallazgo
```

Ejemplo ilustrativo y abreviado; un informe real incluiría las seis áreas. Los datos son ficticios, incluido el sistema `windows-11`, en el que el agente todavía no se ha probado:

```json
{
  "schema_version": "1.0",
  "report_id": "7d0c1c5e-0000-4000-8000-000000000001",
  "collected_at": "2027-01-15T09:30:00Z",
  "overall_status": "critical",
  "agent": {
    "installation_id": "b52f8a10-0000-4000-8000-000000000002",
    "version": "0.1.0",
    "runtime": "powershell-5.1"
  },
  "system": { "os_name": "windows-11", "os_build": 26100 },
  "checks": [
    {
      "id": "disk.free_space",
      "target": "C:",
      "status": "ok",
      "values": { "total_bytes": 499000000000, "free_bytes": 21000000000 }
    },
    {
      "id": "dns.resolve",
      "target": "probe-1",
      "status": "ok",
      "values": { "resolved": true, "duration_ms": 18 }
    },
    {
      "id": "service.state",
      "target": "Spooler",
      "status": "error",
      "error_code": "SERVICE_QUERY_FAILED"
    }
  ],
  "findings": [
    { "rule": "disk.low_space", "rule_version": 1, "target": "C:", "severity": "critical" }
  ],
  "agent_health": { "duration_ms": 4200, "queued_reports": 0, "dropped_reports": 0 }
}
```

`status` indica si se pudo **medir** (`ok`, `not_permitted`, `not_supported`, `timeout`, `error`), no si el equipo está sano. Si un nombre DNS no resuelve, la medición es `ok` con `resolved: false`: se midió bien y el resultado es malo. De valorar el resultado se ocupan las reglas.

**Reglas comunes de formato**

- UTF-8 sin BOM, nombres en inglés y fechas en UTC.
- La unidad va en el nombre: `free_bytes`, `duration_ms`.
- Las listas son siempre listas, aunque tengan uno o ningún elemento.
- Si algo no se pudo medir, se indica en `status`; no se inventa un cero.
- El informe no incluye el `device_id`: el servidor lo obtiene de la credencial.
- Se aplican las exclusiones de [privacidad](AGENT.md#7-privacidad).

**Versiones**

| Cambio | Ejemplo | Versión |
|---|---|---|
| Compatible | Añadir un campo opcional o una comprobación | 1.0 → 1.1 |
| Incompatible | Quitar un campo o cambiar su significado | 1.1 → 2.0 |

Por ahora **solo se acepta la 1.0** (D-37). Más adelante, el servidor aceptaría la versión mayor actual y la anterior. Un informe 1.0 con un campo no definido en el contrato **se rechazará**, para que un agente no pueda introducir datos personales sin previsión. El validador de `Kerass.Core` ya aplica ese criterio; el servicio lo hará cuando lo use.

**Cómo se garantiza que sea común:** habría un único JSON Schema y un conjunto de informes de ejemplo, válidos e inválidos. Los dos agentes y el servidor pasarían las mismas pruebas. **El [esquema 1.0](../CONTRATO.md) ya existe**, con tres ejemplos válidos y veinte inválidos, y `Kerass.Core` valida con él. El servicio lo aplica antes de guardar un informe.

El servidor guarda también su propia hora de recepción, porque el reloj de un equipo puede estar mal. Una desviación grande es, además, un indicador útil.

### Protección frente a duplicados

El caso típico: el servidor guarda el informe, pero la red se corta antes de que llegue la respuesta. El agente no sabe qué pasó y lo envía otra vez. Es correcto que lo haga; perder el informe sería peor.

La protección tiene dos niveles, porque también puede fallar el worker:

1. **Al recibir.** Un registro de recepción guarda equipo, `report_id` y una huella (*hash*) del contenido, con clave única. Se escribe en la misma transacción que el informe y su trabajo: o se guarda todo, o nada.
2. **Al procesar.** Si el worker se interrumpe y repite un trabajo, el resultado debe ser el mismo. Las métricas y las incidencias también tendrían claves únicas. Esta propiedad se llama **idempotencia**: repetir la operación no cambia el resultado.

| Llega un informe | Respuesta |
|---|---|
| Nuevo | 202, se guarda |
| Repetido con el mismo contenido | 202, no se guarda otra vez |
| Mismo `report_id` con contenido distinto | 409, se rechaza y se registra como anomalía |

El registro es una tabla aparte y sin particionar porque PostgreSQL exige que una clave única [incluya la columna de partición](https://www.postgresql.org/docs/18/ddl-partitioning.html). En una tabla dividida por días, el mismo informe podría entrar dos veces en días distintos. Los 30 días de conservación superan con margen las 24 horas de la cola del agente.

### Almacenamiento y volumen

| Dato | Forma | Retención propuesta |
|---|---|---|
| Informe original | JSONB, particionado por día | 7 días |
| Registro de recepción | Tabla sin particionar con clave única | 30 días |
| Métricas | Tabla estrecha: equipo, métrica, hora, valor | 30 días |
| Resumen por hora | Mínimo, media y máximo | 1 año |
| Estado actual | Una fila por equipo y comprobación | Mientras exista el equipo |
| Incidencias, acciones y auditoría | Tablas relacionales | Por decidir |

Estimación para 50 equipos, un informe de 4 KB cada 5 minutos y 15 métricas por informe:

- Informes: 50 × 288 = 14.400 al día. Siete días son unos 100.000, alrededor de **0,4 GB**.
- Métricas: 216.000 filas al día. Treinta días son 6,5 millones, alrededor de **0,65 GB** suponiendo 100 bytes por fila con índices.

PostgreSQL maneja ese volumen sin una base de datos especializada en series temporales.

## 5. Diagnóstico

### De dato a incidencia

```mermaid
flowchart LR
    O["Observacion<br/>C: tiene 4 % libre"] --> H["Hallazgo<br/>incumple una regla"]
    H --> G["Diagnostico<br/>causas posibles y evidencias"]
    G --> I["Incidencia<br/>requiere atencion"]
    I --> R["Recomendacion<br/>accion del catalogo"]
```

Las reglas son **deterministas, versionadas y explicables**. Cada resultado guarda qué regla lo produjo, su versión y los datos usados. La detección estadística o con aprendizaje automático queda descartada al principio: necesita un historial que no existe y cuesta más explicar sus resultados.

### Dónde se evalúa cada regla

La visión establece que los agentes detectan anomalías mediante reglas. Para no duplicar lógica, el reparto sería:

| Pregunta | Dónde | Ejemplo |
|---|---|---|
| ¿Basta un solo informe? | Agente | Disco por debajo del umbral, servicio detenido |
| ¿Hace falta historial, varios equipos o detectar una ausencia? | Servidor | CPU alta sostenida, equipo sin comunicar, fallo DNS en muchos equipos a la vez |

El agente **señala**; solo el servidor **abre incidencias**. Los valores originales viajan siempre, de modo que el servidor puede comprobar o recalcular un hallazgo.

### Evitar ruido

- **Persistencia:** abrir tras varias mediciones seguidas, por ejemplo CPU por encima del 90 % en 3 informes.
- **Umbrales distintos para abrir y cerrar** (histéresis): abrir por encima del 90 % y cerrar por debajo del 80 %.
- **Deduplicación:** equipo + regla + objeto identifican una única incidencia abierta.
- **Mantenimiento:** silenciar avisos durante una ventana programada.
- **Sin datos:** tres informes perdidos pasan el equipo a «sin comunicación», no a «averiado». Puede estar apagado.
- **Caída del propio servidor:** al volver, esperar más de 30 minutos antes de marcar equipos sin comunicación, porque los agentes pueden estar en su espera máxima.

### Ejemplo: «no hay Internet»

Conectividad y DNS forman parte de la primera versión. Las comprobaciones siguen el orden de la red y el primer fallo orienta el diagnóstico:

| Adaptador | Puerta de enlace | DNS | Salida a Internet | Causa más probable |
|---|---|---|---|---|
| Falla | – | – | – | Cable, Wi-Fi o controlador |
| Bien | Falla | – | – | Red local o DHCP |
| Bien | Bien | Falla | – | Servidor DNS o su configuración |
| Bien | Bien | Bien | Falla | Proxy, cortafuegos o proveedor |

El diseño preveía comprobar la salida a Internet con una petición HTTPS propia. El agente actual usa la conectividad que indica Windows.

Es una orientación, no una certeza: por ejemplo, una puerta de enlace puede ignorar el ping y funcionar bien. Por eso el diagnóstico muestra evidencias y causas **posibles**. Además, con la red caída el informe llegará cuando se recupere la conexión.

## 6. Observar, recomendar y ejecutar

| | Observar | Recomendar | Ejecutar |
|---|---|---|---|
| **Qué hace** | Lee el estado | Sugiere una acción | Modifica el equipo |
| **Quién** | Agente | Reglas; IA en la fase 5 | Ejecutor separado |
| **Cambia el equipo** | No | No | Sí |
| **Aprobación humana** | No | No | **Siempre** |
| **Fase** | 1 | 5 con IA; con reglas, por decidir | 4 |

Hasta la fase 4 el agente no contiene código de reparación. Es una garantía más fuerte que tenerlo desactivado. En ninguna fase ejecuta [comandos arbitrarios](SECURITY.md#sin-comandos-arbitrarios).

### Modelo de aprobación

```mermaid
stateDiagram-v2
    [*] --> Propuesta
    Propuesta --> Pendiente: tecnico la solicita
    Propuesta --> Descartada
    Pendiente --> Aprobada: aprobador autoriza
    Pendiente --> Rechazada
    Pendiente --> Caducada
    Aprobada --> Cancelada
    Aprobada --> Caducada
    Aprobada --> Enviada: agente la recoge
    Enviada --> Correcta
    Enviada --> Fallida
    Enviada --> Desconocida: sin respuesta
    Correcta --> Verificada: nueva medicion
    Correcta --> SinEfecto: el problema continua
```

Está **aprobado** que cada reparación se limite por equipo, acción, caducidad y aprobación explícita (R-7). Las reglas recomendadas para aplicarlo son:

- Vale para **una acción, con unos parámetros, en un equipo y una sola vez**. Si algo cambia, hay que aprobar de nuevo.
- El aprobador ve la evidencia, el efecto esperado, el riesgo y si se puede deshacer.
- Caduca (propuesta: 30 minutos). El ejecutor comprueba la caducidad por su cuenta.
- En acciones de riesgo alto, quien solicita no puede aprobar.
- Ni las reglas, ni la IA, ni un sistema ITSM pueden aprobar. **Cerrar o actualizar un ticket nunca autoriza una reparación.**
- «Desconocida» no se reintenta sola: la acción pudo haberse ejecutado.
- Un interruptor general detiene la entrega de órdenes.

El catálogo contendría acciones concretas con parámetros limitados, como «reiniciar el servicio X, si X está en la lista permitida». Nunca «ejecutar este script».

### Papel de la IA (fase 5)

Recibiría un diagnóstico depurado y devolvería un resumen y, como mucho, identificadores de acciones existentes en el catálogo. El servidor descartaría cualquier otro. Su salida se trata como texto no fiable, porque los datos de un equipo podrían contener instrucciones maliciosas dirigidas al modelo.

## 7. Integración ITSM

El núcleo no conocería LEVIAIR. Definiría una interfaz propia (**puerto**) y cada plataforma tendría un **adaptador** que la traduce.

```mermaid
flowchart LR
    INC["Modulo Incidencias"] --> OB[("Bandeja de salida")]
    OB --> WK["Worker"]
    WK --> PT{{"Puerto ITSM"}}
    PT --> F["Adaptador simulado<br/>desarrollo y pruebas"]
    PT -.-> L["Adaptador LEVIAIR<br/>por verificar"]
    PT -.-> O["Otras plataformas"]
```

- **Operaciones del puerto:** crear ticket, añadir comentario y consultar estado. Cada adaptador declara cuáles admite.
- **Bandeja de salida (*outbox*):** la incidencia y el encargo de crear el ticket se guardan en la misma transacción. Si la plataforma está caída, se reintenta sin perder nada.
- **Sin duplicados:** se envía una referencia propia y se guarda la relación entre incidencia y ticket. Si la plataforma no permite detectar repeticiones, un corte justo después de crear el ticket podría duplicarlo. Hay que comprobarlo en cada una.
- **Independencia:** KERASS funciona completo sin ningún ITSM configurado.

### LEVIAIR: qué se ha verificado

Comprobado en 3B.2 con una [copia aislada](../PRUEBA-LEVIAIR.md) de su código, no con la instalación real:

1. **Autenticación:** no hay claves de API. KERASS inicia sesión con una cuenta técnica, mediante cookie y token CSRF.
2. **Permisos:** basta el rol `user`, que crea tickets y solo ve los suyos.
3. **Campos:** tipo, título, descripción y categoría. La prioridad la decide LEVIAIR y siempre es P3.
4. **Referencia:** no hay un campo propio; va en el título y se puede buscar.

Sin verificar, porque KERASS todavía no lo necesita:

5. ¿Se puede relacionar un equipo de KERASS con el inventario de LEVIAIR?
6. ¿Cómo se conocen los cambios de estado: webhook o consulta periódica?

Si falta algo, el cambio en LEVIAIR sería un trabajo aparte, con su propia aprobación.

## 8. Crecimiento

| Señal medida | Siguiente paso |
|---|---|
| El worker acumula retraso | Añadir más procesos worker |
| La API se satura | Añadir réplicas tras el proxy |
| Las consultas históricas son lentas | Revisar índices, particiones y resúmenes; después, valorar TimescaleDB |
| La cola en PostgreSQL limita | Valorar un broker dedicado |

Ninguno de estos pasos se daría antes de medir el problema.

## 9. Qué aporta cada fase

| Fase | Parte de esta arquitectura | Estado |
|---|---|---|
| 1. Agente local PowerShell | Recopiladores, filtro de privacidad, reglas simples e informe JSON en un archivo local | Implementada y cerrada documentalmente |
| 2. Laboratorio virtual | Windows Server, Active Directory y equipos cliente donde validar el agente | Cerrada documentalmente: [validado](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2) en Windows 10; Windows 11, aplazado (D-32) |
| 3. Integración con LEVIAIR | JSON Schema, servicio central mínimo y adaptador de LEVIAIR, tras verificar su API | **3A, en progreso:** [entrega 1](../SERVIDOR.md) completada; de la 2, el [contrato](../CONTRATO.md) (2A), cerrado, y el [validador](../SERVIDOR.md#kerasscore-el-validador) (2B), completado y aprobado, y una ruta provisional que validaba sin guardar (2C), completada y aprobada; su resistencia a entradas hostiles (2D), completada y aprobada; y la [prueba con un único informe real](../SERVIDOR.md#informe-real-bloque-2e) (2E), completada; [entrega 3](../SERVIDOR.md#base-de-datos), base de datos, completada y aprobada; la 4, cerrada, con sus bloques 4A a 4D. **3B (LEVIAIR), en progreso:** 3B.1, 3B.2 y 3B.3, aprobados. Quedan entregas de 3A |
| 4. Reparaciones controladas | Agente C#/.NET, ejecutor, catálogo, firma y aprobaciones | Sin empezar |
| 5. Inteligencia artificial | Adaptador de IA, solo asesoramiento | Sin empezar |

**Por decidir:** el panel no tiene fase asignada. El [alcance del servicio mínimo](PHASE-3.md#alcance) de la fase 3 está propuesto; sus [decisiones pendientes](PHASE-3.md#14-decisiones) se resolverán antes de cada entrega.

El diseño es trabajo preparatorio. Las pruebas, la seguridad y la documentación se aplican en todas las fases.
