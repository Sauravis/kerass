# Fase 3: servicio central. Propuesta de diseño y hoja de trabajo

> **Estado: propuesta del 24 de diciembre de 2026. La [entrega 1](#entrega-1-esqueleto-que-arranca) está completada:** un servicio que responde si está en marcha ([guía](../SERVIDOR.md)). **El bloque 2A de la entrega 2 está cerrado:** el [contrato JSON Schema](../CONTRATO.md) está implementado y probado. **El bloque 2B está completado y aprobado:** un [validador en C#](../SERVIDOR.md#kerasscore-el-validador). **El bloque 2C está completado y aprobado:** una ruta provisional que validaba un informe sin guardarlo (D-39). **El bloque 2D está completado y aprobado:** su resistencia a entradas hostiles (D-40). **El bloque 2E está completado:** un único informe real validado, sin guardarlo (D-41). **La entrega 3 está completada y aprobada:** la [base de datos](../SERVIDOR.md#base-de-datos), con aislamiento (D-42). **De la entrega 4, los bloques 4A y 4B están cerrados** (D-43 y D-44), y el **4C, aprobado:** [alta y recepción guardada](../SERVIDOR.md#alta-de-un-equipo) (D-45). **Del bloque 3B está aprobado el 3B.1,** [incidencias](../SERVIDOR.md#incidencias) y [tickets](../SERVIDOR.md#tickets), con un LEVIAIR simulado (D-46). **La [entrega 9](#entrega-9-envío-desde-el-agente) está completada** y validada con informes ficticios en PowerShell 5.1, también contra el KERASS real, y, contra una API imitada, en la 7.6.6 (D-50). **La [entrega 5](#entrega-5-recepción-sin-duplicados) está completada,** con la consulta desde la herramienta (D-51), comprobada también en la base real con datos ficticios. **La [entrega 6](#entrega-6-fallos-y-límites) está completada,** con pruebas de caída de la base y la descripción OpenAPI (D-52). **La [entrega 7](#entrega-7-https) está completada:** los controles exigidos antes de recibir informes reales están comprobados (D-53). **La [entrega 8](#entrega-8-operación-y-validación-técnica) está completada en bases desechables:** limpieza, copias comprobadas y medición (D-54). **De la [entrega 10](#entrega-10-laboratorio-y-ejecución-programada) están implementados los bloques 10A y 10B,** operación del servidor y agente desatendido (D-55), **y el servidor real está [activado](../SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3)** (10C, fases 1 a 3), sin tareas ni agente instalados. El resto no está implementado, y la fase 3, sin terminar. Están aprobadas la organización de la fase y las tecnologías (P-1 a P-7), la biblioteca de pruebas del contrato (P-8) y la base de datos con su aislamiento (P-9, P-10, P-12 y P-13) y la identidad de los equipos (P-11 y P-14, en [D-43](DECISIONS.md#d-43-identidad-y-credenciales-de-los-equipos) y [D-44](DECISIONS.md#d-44-base-de-datos-de-identidad-y-herramienta-administrativa)), todas en el [apartado 14](#14-decisiones); el resto del diseño sigue siendo una propuesta. El agente puede [darse de alta](../AGENTE-POWERSHELL.md#alta-en-el-servicio-central) en el servicio (bloque 4D, D-49) y [enviarle informes](../AGENTE-POWERSHELL.md#envío-de-informes) a mano (entrega 9, D-50). Los reales siguen sin autorizarse. La referencia de lo aprobado es [DECISIONS.md](DECISIONS.md).

## 1. Qué vamos a construir

Un programa que está siempre encendido, **recibe** los informes de los agentes, **comprueba** que son válidos y de quién vienen, y los **guarda** sin duplicados.

Hoy cada informe se queda en su equipo. Con el servicio central se podrá responder a «¿qué equipos tengo, cuándo informaron por última vez y cómo estaban?».

### Alcance

La hoja de ruta aprobada (D-23) llama a la fase 3 «Integración con LEVIAIR», y D-29 añade un servicio central mínimo. Para respetar ambas cosas, la fase se organiza internamente en dos bloques (D-34), **sin cambiar las cinco fases ni su orden**:

| Bloque | Contenido | En este documento |
|---|---|---|
| **3A** | Servicio central: recibir, validar y guardar | Sí |
| **3B** | Integración con LEVIAIR para crear tickets | No. Tiene su propio diseño ([D-45](DECISIONS.md#d-45-alta-recepción-guardada-e-integración-con-leviair) [D-46](DECISIONS.md#d-46-incidencias-y-envío-de-tickets), [D-47](DECISIONS.md#d-47-prueba-con-una-copia-aislada-de-leviair) y [D-48](DECISIONS.md#d-48-conexión-con-el-leviair-real)) |

La fase 3 no se considerará terminada hasta completar también el bloque 3B.

**Fuera del bloque 3A:** LEVIAIR, incidencias, reglas en el servidor, panel, usuarios con contraseña, configuración remota, reparaciones e IA.

### Diferencias con el diseño preparatorio

El diseño de [OVERVIEW.md](OVERVIEW.md) describe el sistema completo. Para esta primera parte se propone hacer menos:

| Diseño preparatorio | En 3A | Por qué |
|---|---|---|
| API y worker (D-01) | Solo la API y una herramienta de administración | Sin incidencias ni tickets, el worker no tendría trabajo. Solo se añadirá si aparece una necesidad concreta |
| Cola de trabajos en PostgreSQL (D-07) | No se crea | Nadie la consumiría |
| Informes particionados por día | Tabla normal | Unas 100.000 filas en siete días se pueden borrar sin particiones |
| Tabla de métricas y resúmenes | No se crean | Todavía nadie las consulta. Como consecuencia, el historial se limita a los días que se conserven los informes |
| `GET /agent/config` | No se crea | El agente ya tiene configuración local, y recibir configuración aumenta el riesgo |

Las tecnologías están aprobadas: ASP.NET Core con .NET 10 (D-06), PostgreSQL 18 (D-07), Docker Compose (D-15) y contrato JSON versionado (R-1).

## 2. Arquitectura general

```mermaid
flowchart LR
    AG["Agente Windows"] -->|"HTTPS"| API
    subgraph DOC["Docker Compose"]
        API["API<br/>ASP.NET Core"] --> DB[("PostgreSQL 18")]
        ADM["Herramienta de<br/>administracion"] --> DB
    end
    PER["Administrador"] -->|"consola local"| ADM
```

| Pieza | Qué hace | Por qué existe |
|---|---|---|
| **API** | Atiende HTTPS directamente, identifica al agente, valida el informe y lo guarda | Es el corazón del servicio |
| **PostgreSQL** | Guarda equipos, credenciales e informes | Ofrece transacciones y claves únicas, la base del control de duplicados |
| **Herramienta de administración** | Programa de consola: dar de alta equipos, revocarlos, consultar y limpiar | Evita crear una API de administración con usuarios y contraseñas antes de tener panel |

Un **monolito modular** es un único programa dividido por dentro en partes con responsabilidades claras. Aquí habría tres módulos: `Dispositivos` (equipos y credenciales), `Ingesta` (recepción de informes) y `Auditoria`. Es más fácil de entender y de depurar que varios servicios que se hablan por red.

### Qué le ocurre a un informe

```mermaid
sequenceDiagram
    participant A as Agente
    participant P as API
    participant D as PostgreSQL
    A->>P: POST /api/v1/agent/reports
    P->>P: Comprueba tipo y tamano
    P->>D: Busca la credencial
    P->>P: Valida JSON y contrato
    P->>P: Compara installation_id con la credencial
    P->>D: Una transaccion: recepcion, informe y ultimo estado
    alt Nuevo
        P-->>A: 202 accepted
    else Repetido e identico
        P-->>A: 202 duplicate
    else Mismo identificador, otro contenido
        P-->>A: 409
    end
```

El orden importa: primero lo barato y lo que descarta a desconocidos. No se analiza el contenido de alguien que no se ha identificado.

## 3. API REST

Una **API REST** es un conjunto de direcciones web pensadas para programas. `POST` envía algo; `GET` lo consulta. La respuesta lleva un código: 2xx es correcto, 4xx es un error de quien pregunta y 5xx es un error del servidor.

| Ruta | Quién | Identificación | Función |
|---|---|---|---|
| `POST /api/v1/agent/enroll` | Agente nuevo | Token de alta | Cambiar el token por una credencial propia |
| `POST /api/v1/agent/reports` | Agente dado de alta | Credencial | Entregar **un** informe |
| `GET /health/live` | Docker | Ninguna; solo red interna | ¿El programa está en marcha? |
| `GET /health/ready` | Docker | Ninguna; solo red interna | ¿Puede trabajar, incluida la base de datos? |

- **`/v1`** permite cambiar la API en el futuro sin romper los agentes antiguos. Es independiente de `schema_version`, que es la versión del informe.
- **Un informe por petición.** Un lote obligaría a explicar qué parte se aceptó y cuál no.
- **Sin consultas por HTTP todavía.** Para ver equipos e informes se usaría la herramienta de administración. Las consultas web necesitan usuarios y permisos, que corresponden al panel o a 3B.
- **Sin compresión.** Los ejemplos ocupan entre 2 y 3 KB. Aceptarla obligaría a protegerse de archivos pequeños que se expanden hasta agotar la memoria. Un cuerpo comprimido recibe 415.

### Respuestas al enviar un informe

| Código | Significado | Qué deberá hacer el agente |
|---|---|---|
| 202 | Guardado, o ya lo estaba | Borrarlo de la cola |
| 400 | No es un JSON correcto | Apartarlo |
| 401 | Credencial ausente, desconocida o revocada | Conservarlo, esperar el máximo y avisar |
| 403 | El `installation_id` no corresponde a la credencial | Igual que 401 |
| 408 | El informe tarda más de 30 segundos en llegar | Conservarlo y reintentar |
| 409 | Mismo `report_id` con otro contenido | Apartarlo |
| 413 | Demasiado grande (más de 256 KB) | Apartarlo |
| 415 | No es `application/json`, o viene comprimido | Apartarlo |
| 422 | JSON correcto que no cumple el contrato | Apartarlo |
| 429 | Demasiadas peticiones | Esperar lo que indique `Retry-After` |
| 500 o 503 | Fallo del servidor, servidor ocupado, base de datos no disponible o validación que agota su plazo | Conservarlo y reintentar |

El 202 solo se envía **después** de confirmar la transacción: nunca se dice «recibido» sin haberlo guardado.

Los errores usan el formato estándar *Problem Details* (RFC 9457), con un código propio y estable como `report_conflict`. No incluyen consultas SQL, rutas ni valores recibidos.

La descripción **OpenAPI** de estas rutas, un documento que explica la API a personas y herramientas, está en [`contracts/openapi.json`](../CONTRATO.md#descripción-de-la-api). Se escribe a mano y se compara con la API en las pruebas (D-52).

## 4. Identidad y autenticación

> Aprobada, con cambios, en [D-43](DECISIONS.md#d-43-identidad-y-credenciales-de-los-equipos): el código de alta dura **15 minutos**, y no una hora; la credencial se busca directamente por su hash, sin identificador público ni comparación aparte. Si este apartado dice otra cosa, prevalece D-43. Está implementada en el servicio (bloque 4C) y en el agente (bloque 4D).

Dos ideas distintas: **identificar** es decir quién eres; **autenticar** es demostrarlo.

| Dato | Quién lo crea | Es secreto | Uso |
|---|---|---|---|
| `installation_id` | El agente; ya existe | No | Reconocer la instalación |
| `device_id` | El servidor | No | Identificar el equipo y su historial |
| Token de alta | El administrador | **Sí**, durante una hora | Autorizar un alta, una sola vez |
| Credencial | El servidor | **Sí** | Demostrar la identidad en cada envío |

### Alta de un equipo

1. El administrador ejecuta la herramienta, que crea la ficha del equipo y muestra un token. Solo se ve una vez.
2. El agente envía el token y su `installation_id`.
3. En una única transacción, el servidor comprueba y consume el token, asocia el `installation_id` y crea la credencial.
4. El agente recibe la credencial y la guarda cifrada.

**Si la respuesta se pierde**, el token ya está gastado y el agente no tiene credencial. El administrador emite otro token para la **misma ficha** y la credencial anterior queda revocada al usarlo. El mismo procedimiento sirve para reinstalar un equipo o renovar su credencial, así que no hace falta otra ruta.

### Credencial

Sería un secreto aleatorio de 256 bits por equipo, como recomienda D-11, precedido de un identificador público que permite buscarlo. Viaja en la cabecera `Authorization: Bearer`, nunca en la dirección, porque las direcciones acaban en los registros.

- El servidor guarda solo el **hash** SHA-256: una huella de la que no se puede obtener el original. Si alguien copia la base de datos, no consigue credenciales utilizables.
- Para contraseñas de personas haría falta un hash lento, porque se pueden adivinar. Un valor aleatorio de 256 bits no se puede adivinar, así que basta uno rápido.
- La comparación se hace en tiempo constante, para que la duración no dé pistas.
- Revocar tiene efecto en la siguiente petición.
- **El equipo se deduce siempre de la credencial, nunca del informe.** Un equipo comprometido podría mentir sobre sí mismo, pero no hacerse pasar por otro.

mTLS, los certificados por agente, sigue previsto antes de la fase 4 o de cualquier uso real.

## 5. Validación del contrato

El contrato actual **no cambia**. Está descrito en un **JSON Schema**, un archivo que dice qué campos, tipos y valores se admiten. Está implementado y probado desde el bloque 2A ([guía](../CONTRATO.md)), como exigía D-27 antes de conectar agente y servidor. El [validador](../SERVIDOR.md#kerasscore-el-validador) de `Kerass.Core` lo aplica desde el bloque 2B, y el servicio lo usa antes de guardar cada informe desde el 4C.

La referencia es lo que el agente produce de verdad: la lista permitida de `agent/src/Kerass.Report.psm1`, sus reglas y sus pruebas. El esquema describe ese comportamiento, **no uno idealizado**. Por ejemplo, el agente garantiza que un porcentaje no es negativo, pero no comprueba que sea como máximo 100. Exigirlo en el esquema podría rechazar informes reales.

### Niveles de validación

| Nivel | Ejemplo de lo que detecta | Respuesta |
|---|---|---|
| 1. Transporte | Demasiado grande o de otro tipo | 413 o 415 |
| 2. Sintaxis | Falta una llave o hay una clave repetida | 400 |
| 3. Versión | `schema_version` no admitida | 422 |
| 4. Estructura | Falta `report_id`, texto donde va un número | 422 |
| 5. Coherencia | `status: ok` sin `values`, o un error sin `error_code` | 422 |
| 6. Identidad | `installation_id` de otro equipo | 403 |

Un campo desconocido se detecta en el nivel 4.

También se limitan las listas a 200 comprobaciones y 200 hallazgos. Es un margen amplio: la configuración admite 20 servicios y 5 nombres DNS.

### Campos desconocidos

**Un informe 1.0 con un campo no definido en el contrato se rechaza**, tanto en las pruebas como en `Kerass.Core` (D-37). La respuesta HTTP prevista es 422. Lo mismo se aplica a una comprobación o una regla desconocida.

- **Por qué:** el esquema y el servidor siguen el mismo criterio, y no pueden entrar datos personales no previstos.
- **Consecuencia:** para añadir un campo hará falta una versión nueva del contrato, y el servidor deberá admitirla **antes** de que los agentes la envíen.

El error no repite ni el valor ni el nombre recibidos. El diseño anterior aceptaba el informe y descartaba el campo.

### Dónde se valida

- El **esquema** es la referencia publicada y la única definición de las reglas.
- **`Kerass.Core`** lo interpreta directamente y añade lo que no puede expresar: límites, fechas reales y rango de los números (D-38).
- La misma colección de informes válidos e inválidos pasa por `Kerass.Core` y por `JsonSchema.Net`. Si no coinciden, la prueba falla.

El diseño anterior repetía las reglas en tipos de C#. Esos tipos se decidirán cuando haya que guardar informes.

Para las pruebas se usa `JsonSchema.Net` 8.0.5, con licencia MIT (D-37). Las versiones posteriores [piden una cuota](https://feed.nuget.org/packages/JsonSchema.Net/9.3.0/License) a quien ingresa 10.000 dólares anuales o más.

.NET 10 permite [rechazar claves repetidas](https://learn.microsoft.com/en-us/dotnet/core/whats-new/dotnet-10/libraries), algo que por defecto acepta. `Kerass.Core` lo activa.

### Carencia conocida del contrato

El informe no dice si la red se declaró aislada (D-31). El servidor puede guardar los hallazgos del agente, pero no recalcular con seguridad los de DNS e Internet. **No bloquea 3A.** Habría que decidir antes de 3B si se añade un campo opcional en una versión 1.1.

## 6. Informes duplicados

El caso típico: el servidor guarda el informe, pero la red se corta antes de que llegue la respuesta. El agente lo reenvía, y hace bien.

La solución es que repetir la operación no cambie el resultado. Se llama **idempotencia**:

1. Se calcula el hash de los bytes recibidos.
2. Dentro de una transacción se intenta anotar equipo, `report_id` y hash. La clave única de PostgreSQL impide dos anotaciones iguales.
3. Si es nueva, se guarda el informe y se confirma todo junto.
4. Si ya existía, se compara el hash: igual es 202; distinto es 409 y queda en la auditoría.

**Por qué no basta con preguntar antes «¿existe?»:** dos envíos simultáneos podrían recibir ambos un «no» y guardarse los dos. La clave única lo decide en un solo paso.

El agente debe reenviar **los mismos bytes**. Si volviera a generar el JSON, un simple espacio cambiaría el hash y provocaría un 409.

**Límite asumido:** el registro de recepción se conserva 30 días. Un informe reenviado después se trataría como nuevo. La cola del agente es de 24 horas, por lo que no debería ocurrir en el uso normal.

### Orden y relojes equivocados

Los informes pueden llegar desordenados y el reloj de un equipo puede estar mal. Si el servidor se fiara sin más de `collected_at`, un equipo con fecha de 2035 mantendría ese informe como «el último» durante años.

Se propone una **hora efectiva**:

- Normalmente es `collected_at`.
- Si está más de 5 minutos en el futuro o más de 25 horas en el pasado, se usa la hora de recepción y el informe se marca con `clock_suspect`.
- El último estado solo se actualiza con un informe de hora efectiva posterior; si coincide, decide la hora de recepción.

El valor original se conserva. Un reloj incorrecto no es motivo para rechazar un informe.

## 7. Modelo de datos

> La entrega 3 ha creado `organizations`, `devices` y `reports`, con lo aprobado en [D-42](DECISIONS.md#d-42-base-de-datos-y-aislamiento). Las tablas de códigos, credenciales y auditoría, creadas en el bloque 4B.1, están definidas en [D-44](DECISIONS.md#d-44-base-de-datos-de-identidad-y-herramienta-administrativa), que prevalece sobre las tres filas de abajo. El último estado y la hora efectiva se guardan desde el bloque 3B.1 en una tabla propia, `device_status` ([D-46](DECISIONS.md#d-46-incidencias-y-envío-de-tickets)), no en columnas de estas tablas.

```mermaid
erDiagram
    ORGANIZATIONS ||--o{ DEVICES : tiene
    DEVICES ||--o{ ENROLLMENT_TOKENS : recibe
    DEVICES ||--o{ AGENT_CREDENTIALS : usa
    DEVICES ||--o{ REPORTS : envia
    ORGANIZATIONS ||--o{ AUDIT_LOG : genera
```

| Tabla | Columnas principales | Reglas |
|---|---|---|
| `organizations` | `id`, `name`, `created_at` | Al principio, una sola |
| `devices` | `id`, `organization_id`, `alias`, `installation_id`, `created_at`, `last_seen_at`, `last_report_id`, `last_effective_at`, `last_status`, `last_agent_version` | `installation_id` único dentro de la organización; vacío hasta el alta |
| `enrollment_tokens` | `id`, `organization_id`, `device_id`, `token_hash`, `expires_at`, `used_at` | Un solo uso |
| `agent_credentials` | `id`, `organization_id`, `device_id`, `secret_hash`, `created_at`, `revoked_at` | Una activa por equipo |
| `reports` | `organization_id`, `device_id`, `report_id`, `content_hash`, `schema_version`, `collected_at`, `received_at`, `effective_at`, `clock_suspect`, `overall_status`, `body` | **Clave única: organización, equipo e informe.** `body` es JSONB, ya validado: un informe con campos desconocidos no llega aquí |
| `audit_log` | `id`, `organization_id`, `occurred_at`, `actor`, `action`, `subject`, `result` | Solo se añaden filas |

Puntos que conviene entender:

- **Columnas y JSONB a la vez.** Lo que se busca con frecuencia va en columnas; el informe completo, en `body`. JSONB es un tipo de PostgreSQL que guarda JSON y permite consultarlo.
- **Una sola tabla para la recepción y el informe (D-42).** `body` se puede vaciar a los 7 días y seguir reconociendo duplicados durante 30 con el resto de la fila.
- **Índice por equipo y hora de recepción**, para obtener rápido los últimos informes. La entrega 5 lo ha mantenido (D-51): la lista sigue el orden de recepción, y el último estado está en su propia tabla.
- **Fechas `timestamptz`**, que evitan errores de zona horaria.
- **El alias** debe describir el puesto («Recepción 2»), no a la persona.

### Organizaciones y aislamiento

`organization_id` está en todas las tablas de datos, como recomienda D-12, aunque solo exista una organización. Las claves foráneas lo incluyen, para que un informe no pueda apuntar a un equipo de otra.

La segunda barrera es **RLS** (*Row-Level Security*): PostgreSQL oculta las filas de otras organizaciones aunque el programa olvide un filtro. Hay una dificultad: al buscar una credencial todavía no se sabe a qué organización pertenece. Se resolvería con una función de base de datos que haga **solo** esa búsqueda y devuelva lo mínimo. Lo mismo ocurre con el token de alta. Ambas funciones necesitarán pruebas propias.

### Cuentas de base de datos

| Cuenta | La usa | Puede |
|---|---|---|
| Propietaria | Las migraciones | Crear y modificar tablas |
| API | El servicio | Leer su equipo, añadir informes y actualizar su último estado y sus incidencias (D-46). Ni borra informes ni cambia tablas |
| Administración | La herramienta de consola | Gestionar equipos y limpiar datos antiguos |

Una **migración** es un cambio de la estructura guardado como archivo numerado: permite recrear la base desde cero. Las aplica un contenedor aparte antes de arrancar la API, no la propia API, porque entonces necesitaría permisos de propietaria.

### Acceso desde C#

**`Npgsql` con SQL propio, sin Entity Framework Core** (D-42). Npgsql es el conector: envía a PostgreSQL las órdenes que escribimos. EF Core traduciría entre objetos y tablas, pero para tan pocas consultas añade una pieza más, y lo delicado (permisos, RLS e inserción sin duplicados) habría que escribirlo en SQL igualmente.

### Conservación y volumen

Las dos primeras filas están aprobadas en D-42 y la auditoría, en D-44. Su limpieza está implementada (D-54). La de los tokens, no: falta autorizarla.

| Dato | Plazo |
|---|---|
| Contenido de los informes | 7 días, y siempre el último de cada equipo |
| Resto de la fila del informe | 30 días |
| Tokens usados o caducados | 30 días |
| Equipos | Hasta que se eliminen a mano |
| Auditoría | 1 año |

Con 50 equipos y un informe cada 5 minutos serían 14.400 al día, unos 0,4 GB por semana según la estimación previa. **Medido en la entrega 8: 186 MB** con los informes de ejemplo ([detalle](../SERVIDOR.md#capacidad)). No hacen falta particiones con ese volumen.

## 8. Seguridad

SECURITY.md exige, [antes de recibir informes](SECURITY.md#10-controles-mínimos-por-etapa), TLS, credencial por agente, validación, control de duplicados, límites y aislamiento probado. Por eso **ningún informe real se envía hasta terminar la entrega 7**, salvo la excepción única y ya agotada de D-41; antes se usan datos ficticios.

### Comunicaciones

> Aprobado en [D-43](DECISIONS.md#d-43-identidad-y-credenciales-de-los-equipos) e implementado en el bloque 4A: **la API atiende HTTPS directamente**, con un certificado de desarrollo, y se publica solo en `127.0.0.1`.

TLS cifra la conexión y demuestra al agente que habla con el servidor correcto. En desarrollo se usa un certificado propio, que [se crea al arrancar](../SERVIDOR.md#https).

- El agente validará siempre el certificado. No habrá una opción para ignorarlo.
- Usará TLS 1.2 o superior y solo direcciones `https://`. No seguirá redirecciones, para no entregar la credencial a otro sitio.
- Un puerto publicado solo en `127.0.0.1`, distinto de los de LEVIAIR (8080, 8025 y 3307). Es el 5443 de la API; PostgreSQL no se publica.

**Riesgo que hay que conocer:** para que Windows confíe en ese certificado hay que instalar su parte pública. No es una autoridad: no puede firmar certificados para otros sitios. Quien consiguiera su clave privada sí podría hacerse pasar por este servicio ante ese usuario. La clave se queda en un volumen de Docker, no se copia ni se sube a Git, y el certificado se retira al terminar. Instalarlo modifica el equipo y requerirá tu autorización.

### Límites

| Límite | Valor inicial |
|---|---|
| Tamaño del informe | 256 KB, en la API |
| Informes por equipo | 60 por minuto |
| Intentos de alta | 10 por minuto |
| Duración de una petición | 30 segundos |

El límite de altas por dirección IP puede no distinguir equipos en Docker Desktop, si todos llegan con la dirección de la red interna. Para el laboratorio bastaría un límite global; la protección principal es que el token no se puede adivinar.

### Almacenamiento y secretos

- Contraseñas de la base de datos en `.env`, ya excluido de Git, con un `.env.example` sin valores reales.
- Ningún registro contiene la cabecera `Authorization`, tokens ni el cuerpo de los informes.
- La dirección IP de origen puede aparecer en los registros técnicos; se limitará su tamaño y conservación.
- PostgreSQL no cifra sus archivos por sí mismo. En el laboratorio la protección es la del equipo; en un uso real haría falta cifrar el disco y las copias.
- Los contenedores se ejecutan sin privilegios de administrador cuando la imagen lo permita, y con versiones fijadas.

## 9. Errores, reintentos y disponibilidad

**Disponibilidad** es estar en funcionamiento cuando se necesita. Aquí habrá un solo servidor, así que habrá paradas. El objetivo no es evitarlas, sino **no perder informes** durante una parada menor que la cola del agente.

| Fallo | Comportamiento previsto |
|---|---|
| El servidor está apagado | El agente guarda en su cola y reintenta a los 5, 10, 20 y 30 minutos, con variación aleatoria |
| PostgreSQL no responde | La API contesta 503, **nunca 401**: no poder comprobar una credencial no significa que sea falsa |
| Corte a mitad de guardado | La transacción se deshace entera |
| Corte después de guardar | El reenvío se reconoce como duplicado |
| Un contenedor se cae | `compose.yaml` pide a Docker que reinicie solo la base y la API, sin migrar (D-55). Falta aplicarlo a los contenedores reales |
| Reinicio ordenado | La API termina las peticiones en curso |
| Informe que siempre provoca un 500 | El agente envía primero el más reciente, así que no bloquea los nuevos; caduca con la cola |

La cola y las esperas **existen desde la entrega 9**, pero la orden de envío la da una persona: la [ronda automática](../AGENTE-POWERSHELL.md#ejecución-automática) está preparada, pero no instalada. Su diseño está en [AGENT.md](AGENT.md#8-errores-reintentos-y-recuperación) y su funcionamiento, en la [guía del agente](../AGENTE-POWERSHELL.md#envío-de-informes).

`live` y `ready` son distintos a propósito: si falla PostgreSQL, la API sigue viva pero no está lista. Reiniciarla no arreglaría nada.

**Copias de seguridad:** una copia no comprobada no es una copia. Desde la entrega 8, cada copia automática [se restaura y se compara](../SERVIDOR.md#copias-de-seguridad) antes de darla por buena. Se tratan como datos privados, fuera del repositorio.

## 10. Pruebas

| Tipo | Qué comprueba | Con qué |
|---|---|---|
| Unitarias | Validación, hora efectiva, hash | xUnit, sin base de datos |
| De contrato | Esquema y servidor coinciden en los mismos ejemplos | Informes ficticios |
| De integración | Duplicados, transacciones, permisos y RLS | La API contra **PostgreSQL real** |
| De extremo a extremo | Agente, API y base de datos juntos | Equipo Windows |
| De carga | Las cifras estimadas | Simulador con datos ficticios |

Se usa PostgreSQL real porque una base simulada no reproduce claves únicas concurrentes ni RLS, que es justo lo delicado.

Casos que no pueden faltar:

- Veinte envíos simultáneos del mismo informe dejan una sola fila.
- Una credencial revocada deja de funcionar en la siguiente petición.
- Un equipo no puede escribir en otro, ni una organización leer otra, aunque se quite el filtro del programa.
- Con PostgreSQL detenido se responde 503 y, al volver, todo funciona.
- Los registros no contienen secretos.

Como en las fases anteriores, se introducirían errores a propósito para comprobar que las pruebas los detectan.

### Integración con el agente

1. **Sin tocar el agente:** los ejemplos y los informes creados por sus pruebas se validan con el esquema.
2. **Simulador:** envía informes ficticios, repetidos y defectuosos.
3. **Agente con envío**, en el equipo de desarrollo y con PowerShell 5.1 (entrega 9).
4. **Laboratorio**, con PowerShell 5.1 y 7.6.6 (entrega 10).

El envío es un **módulo y un script separados**, implementados en la entrega 9. `Invoke-KerassAgent.ps1` sigue funcionando sin red y sin servidor. El envío exige un alta explícita y usa una cola propia, sin subir los informes antiguos ya acumulados.

Detalles de PowerShell 5.1 que se han cuidado: enviar bytes y no texto, para no alterar tildes ni el hash; asegurar TLS 1.2; y usar las mismas clases de .NET en ambas versiones, porque sus comandos web tratan los errores de forma distinta.

## 11. Organización del proyecto

Estructura prevista al terminar 3A. Lo que ya existe está en la [guía del servicio](../SERVIDOR.md#cómo-está-organizado).

```text
kerass/
├── agent/                       Alta (4D), cola y envío (entrega 9)
├── contracts/
│   ├── examples/                Los tres actuales, sin cambios
│   ├── report.schema.json       Nuevo: esquema 1.0
│   ├── invalid/                 Nuevo: informes que deben rechazarse
│   └── openapi.json             Nuevo: descripción de la API
├── server/
│   ├── Kerass.Server.slnx       Solución que agrupa los proyectos
│   ├── src/
│   │   ├── Kerass.Api/          Rutas HTTP, autenticación y límites
│   │   ├── Kerass.Core/         Módulos: Dispositivos, Ingesta, Auditoria
│   │   └── Kerass.Admin/        Herramienta de consola
│   └── tests/
│       ├── Kerass.UnitTests/
│       └── Kerass.IntegrationTests/
├── deploy/
│   ├── compose.yaml            Servicio y pruebas
│   └── .env.example
└── docs/
```

`Api` y `Admin` son dos entradas al mismo `Core`, donde están las reglas. Así no se escriben dos veces.

### SDK de .NET: en contenedor

El **SDK** es el conjunto de herramientas para compilar C#. El equipo de desarrollo usa Windows 10 Pro 22H2, y la [lista oficial de .NET 10](https://github.com/dotnet/core/blob/main/release-notes/10.0/supported-os.md) **no incluye esa versión**; de Windows 10 solo figuran ediciones Enterprise, IoT o LTSC. Podría funcionar, pero sin soporte.

Por eso se compilará y probará dentro del contenedor oficial del SDK (D-35), que usa Linux, un sistema admitido. Ventajas: no se instala nada en Windows y el entorno es repetible. Inconvenientes: comandos más largos, descargas de imágenes y menos ayuda del editor. Las pruebas usarían un PostgreSQL temporal en el mismo Compose, sin dar a los contenedores control sobre Docker.

### Compatibilidad comprobada

Hay dos comprobaciones, ambas del 24 de diciembre de 2026: una documental y una [prueba en marcha](#prueba-en-marcha-de-net-10-y-postgresql-18).

#### Comprobación documental

Hecha leyendo documentación oficial, los metadatos publicados de imágenes y paquetes, y el estado del equipo:

| Pieza | Resultado |
|---|---|
| Docker Desktop y Windows | Compatible: los [requisitos de Docker](https://docs.docker.com/desktop/setup/install/windows-install/) admiten Windows 10 Pro 22H2 (19045) y WSL 2.1.5 o posterior. El equipo tiene WSL 3.0.5, el cliente de Docker 29.10.2 y Compose 5.8.1 |
| .NET 10 LTS | [Soporte hasta el 14 de noviembre de 2028](https://dotnet.microsoft.com/en-us/platform/support/policy/dotnet-core). Hay imágenes oficiales para el procesador del equipo (`linux/amd64`), con .NET 10.0.16 y SDK 10.0.405 |
| .NET 10 en Windows 10 Pro 22H2 | **No figura como admitido.** Se evita con el SDK en contenedor |
| PostgreSQL 18 | [Soporte hasta el 14 de noviembre de 2030](https://www.postgresql.org/support/versioning/). Imagen oficial con la 18.7 |
| Entity Framework Core y PostgreSQL | El proveedor Npgsql 10.0.4 está hecho para .NET 10, exige EF Core 10.0.15 o posterior de la misma serie y [contempla PostgreSQL 18](https://www.npgsql.org/efcore/release-notes/10.0.html). Al final no se usa EF Core (D-42) |
| Pruebas | xUnit 4.0.4 (paquete `xunit.v3`) admite .NET 8 y posteriores |
| Caddy | Imagen oficial 2.11.9 para el procesador del equipo |
| Memoria | 16 GB en total; unos 8,7 GB libres en ese momento, con Docker parado |

No se ha encontrado ninguna incompatibilidad que obligue a cambiar una decisión. PostgreSQL 19 ya está publicado, pero es reciente y no aporta nada necesario aquí.

La imagen de PostgreSQL 18 [guarda los datos en otra carpeta](https://hub.docker.com/_/postgres/): el volumen se monta en `/var/lib/postgresql`, no en `/var/lib/postgresql/data` como en las anteriores.

#### Prueba en marcha de .NET 10 y PostgreSQL 18

**Resultado: correcto. La compatibilidad básica está comprobada en este equipo.** Una aplicación de consola mínima y desechable, creada fuera del repositorio, guardó un dato en PostgreSQL, lo leyó y lo mostró. No forma parte de KERASS ni es el inicio de la entrega 1.

| Componente | Versión utilizada |
|---|---|
| Docker Engine | 29.10.2 |
| PostgreSQL | 18.7 |
| SDK de .NET | 10.0.405, en contenedor |
| .NET y ASP.NET Core | 10.0.16, incluidos en la imagen del SDK. ASP.NET Core estaba presente, pero no se utilizó |
| Npgsql | 10.0.4 |

| Comprobación | Resultado |
|---|---|
| Compilación | Correcta: 0 errores y 0 avisos |
| Insertar y leer un registro JSONB | Correcto; se conservaron la «ñ» y las tildes |
| Recrear el contenedor de PostgreSQL | El dato seguía ahí |
| Imágenes descargadas | SDK de .NET, 1,3 GB; PostgreSQL, 676 MB |
| Espacio libre en C: después de la prueba | 104,4 GB |
| Memoria | PostgreSQL, 39 MB casi sin actividad; contenedor del SDK, 234 MB como máximo |

- **No se instaló .NET en Windows** ni se modificó ningún archivo del proyecto durante la prueba.
- Se eliminaron los contenedores, los volúmenes, la red y el proyecto temporal. Las dos imágenes se conservan.
- **Memoria del equipo:** la RAM libre bajó de 8,9 a 2,5 GB con Docker y los contenedores de LEVIAIR encendidos. Estos arrancan solos al abrir Docker Desktop, así que conviene detenerlos al trabajar en KERASS.
- **Estado al terminar:** Docker Desktop quedó cerrado y los seis contenedores de LEVIAIR, detenidos temporalmente, sin eliminar sus datos.
- **Para la entrega 1:** PostgreSQL rechaza conexiones mientras arranca. Habrá que esperar a que esté listo.

**Lo que esta prueba no valida:**

| Sin comprobar | Cuándo se comprobará |
|---|---|
| Una API ASP.NET Core en funcionamiento | [Comprobado](../SERVIDOR.md#resultados) después, en la entrega 1 |
| Docker Compose: los contenedores se iniciaron uno a uno | [Comprobado](../SERVIDOR.md#resultados) después, en la entrega 1 |
| Entity Framework Core | No se usará (D-42) |
| HTTPS mediante Caddy | No se usará por ahora (D-43). La imagen no se ha descargado |
| Comportamiento bajo carga | Medido en parte en la [entrega 8](../SERVIDOR.md#capacidad): volumen de datos, no envíos simultáneos |
| Integración con LEVIAIR | Bloque 3B |

## 12. Entregas

Cada entrega termina con pruebas, documentación y **tu revisión antes de empezar la siguiente**. Autorizar una no autoriza las demás.

```mermaid
flowchart LR
    E0["0 Decisiones"] --> E1["1 Esqueleto"] --> E2["2 Contrato"] --> E3["3 Base de datos"] --> E4["4 Identidad"] --> E5["5 Recepcion"]
    E5 --> E6["6 Fallos y limites"] --> E7["7 TLS"] --> E8["8 Operacion"] --> E9["9 Envio del agente"] --> E10["10 Laboratorio"]
```

### Entrega 0. Decisiones

- **Objetivo:** saber qué se va a construir antes de programar.
- **Tareas:** revisar este documento, resolver las decisiones necesarias del [apartado 14](#14-decisiones) y anotar el resultado en DECISIONS.md, CLAUDE.md, la visión y el README.
- **Aprenderás:** a separar una recomendación de una decisión y a dejar escrito el porqué.
- **Criterios de aceptación:** cada decisión necesaria para la entrega 1 está aprobada o descartada, y ningún documento se contradice.

### Comprobación previa a la entrega 1

- **Objetivo:** confirmar en este equipo, antes de escribir el servicio, que .NET 10 y PostgreSQL 18 funcionan juntos.
- **Resultado:** [correcto](#prueba-en-marcha-de-net-10-y-postgresql-18), el 24 de diciembre de 2026. Caddy se dejó para una prueba posterior de HTTPS.
- **Qué no significa:** esta comprobación no forma parte de ninguna entrega.

### Entrega 1. Esqueleto que arranca

- **Objetivo:** un servicio mínimo que responde «estoy vivo».
- **Tareas:** crear la solución, la ruta `/health/live`, su prueba, la imagen y el Compose.
- **Aprenderás:** qué son un proyecto y una solución de C#, una petición HTTP, una imagen, un contenedor y un volumen.
- **Criterios de aceptación:** un comando documentado arranca el servicio y otro ejecuta las pruebas; se accede solo desde el propio equipo; la memoria usada queda anotada.
- **Estado: completada.** Implementada, revisada y aprobada el 24 de diciembre de 2026. Se cumplen los criterios, con 3 de 3 pruebas correctas ([resultados y limitaciones](../SERVIDOR.md#resultados)).
- **Concretado al implementarla:** las pruebas están en `Kerass.IntegrationTests`; `Kerass.UnitTests` se ha creado en el bloque 2A y `Kerass.Core`, en el 2B. Basta un `compose.yaml` para el servicio y las pruebas.

### Entrega 2. Contrato y validación

- **Estado:** los cinco bloques están completados. Cada uno necesitó su autorización:

  | Bloque | Contenido | Estado |
  |---|---|---|
  | 2A | [JSON Schema](../CONTRATO.md), ejemplos inválidos y sus pruebas | Cerrado: implementado y probado, con [mejoras pendientes](../CONTRATO.md#mejoras-pendientes) |
  | 2B | [Validador](../SERVIDOR.md#kerasscore-el-validador) en `Kerass.Core`, sin tipos de C# del informe (D-38) | Completado y aprobado: [241 pruebas correctas de 241](../SERVIDOR.md#kerasscore-bloque-2b) |
  | 2C | Ruta HTTP provisional que validaba sin guardar (D-39), sustituida en el 4C | Completado y aprobado: [299 pruebas correctas de 299](../SERVIDOR.md#recepción-http-bloque-2c) |
  | 2D | [Casos hostiles](../SERVIDOR.md#casos-hostiles-bloque-2d) y registros sin datos (D-40) | Completado y aprobado: [354 pruebas correctas de 354](../SERVIDOR.md#casos-hostiles-bloque-2d) y prueba desde un móvil |
  | 2E | [Prueba con un informe real](../SERVIDOR.md#informe-real-bloque-2e) del agente (D-41) | Completado: 1 de 1 válido |

- **Objetivo:** distinguir un informe correcto de uno incorrecto, todavía sin guardarlo.
- **Tareas:** escribir el JSON Schema 1.0, los ejemplos inválidos y el validador.
- **Aprenderás:** JSON Schema, tipos, versionado y pruebas basadas en ejemplos.
- **Criterios de aceptación:** los tres ejemplos actuales y los informes generados en PowerShell 5.1 son válidos sin modificar el agente; cada ejemplo inválido se rechaza por el motivo esperado; esquema y servidor coinciden en todos los ejemplos, y ambos rechazan un informe 1.0 con campos no definidos en el contrato. **Los bloques 2A y 2B cumplen la parte del esquema y del validador;** el 2C comprueba lo mismo por HTTP con los 23 ejemplos.

### Entrega 3. Base de datos y aislamiento

- **Estado:** completada y aprobada, con [396 pruebas correctas de 396](../SERVIDOR.md#base-de-datos-entrega-3) y [limitaciones pendientes](../SERVIDOR.md#limitaciones). Incluye el guardado sin duplicados, que se adelantó de la entrega 5 y que usa la ruta HTTP desde el bloque 4C.

- **Objetivo:** guardar datos con reglas que la propia base hace cumplir.
- **Tareas:** añadir PostgreSQL, las migraciones, las tres cuentas, RLS y `/health/ready`.
- **Aprenderás:** tablas, claves, índices, transacciones, migraciones y mínimo privilegio.
- **Criterios de aceptación:** la base se crea desde cero con un comando; los datos sobreviven a recrear el contenedor; la cuenta de la API no puede cambiar tablas ni ver otra organización.

### Entrega 4. Identidad de los equipos

- **Estado:** diseño aprobado en [D-43](DECISIONS.md#d-43-identidad-y-credenciales-de-los-equipos), con el bloque 4A validado y cerrado. Se divide en cuatro bloques, cada uno con su autorización:

  | Bloque | Contenido | Estado |
  |---|---|---|
  | 4A | HTTPS en la API y, una vez comprobado, retirada de HTTP | **Validado y cerrado:** [solo HTTPS](../SERVIDOR.md#https), con 403 pruebas correctas de 403 |
  | 4B | Migración, funciones, permisos y herramienta administrativa, en [cuatro bloques](DECISIONS.md#d-44-base-de-datos-de-identidad-y-herramienta-administrativa): 4B.1 a 4B.4 | Implementado, probado y [aplicado al entorno del usuario](../SERVIDOR.md#entorno-del-usuario-bloque-4b4) |
  | 4C | Alta, autenticación, límites y guardado de informes ([D-45](DECISIONS.md#d-45-alta-recepción-guardada-e-integración-con-leviair)) | [Implementado y probado](../SERVIDOR.md#alta-y-recepción-guardada-bloque-4c) y aprobado |
  | 4D | Alta y credencial protegida en el agente, sin envío de informes ([D-49](DECISIONS.md#d-49-alta-y-credencial-en-el-agente)) | [Implementado, validado en PowerShell 5.1](../AGENTE-POWERSHELL.md#pruebas-del-alta-bloque-4d) y cerrado. También [validado en PowerShell 7.6.6](../AGENTE-POWERSHELL.md#validación-del-alta-en-powershell-7), contra una API imitada |

- **Objetivo:** que cada equipo tenga una credencial propia y revocable.
- **Tareas:** herramienta de administración (crear, listar, emitir token y revocar), ruta de alta, autenticación y auditoría.
- **Aprenderás:** autenticación frente a autorización, hash, secretos aleatorios y revocación.
- **Criterios de aceptación:** un token sirve una vez, también con dos usos simultáneos, y caduca; no hay secretos en claro en la base ni en los registros; una credencial revocada recibe 401.

### Entrega 5. Recepción sin duplicados

- **Estado:** **completada.** El bloque 4C adelantó la ruta definitiva, el guardado y el conflicto 409 (D-45). El 3B.1 añadió la hora efectiva y el último estado (D-46). La [consulta desde la herramienta](../SERVIDOR.md#consultar-el-estado-y-los-informes) está implementada (D-51), con [714 pruebas correctas de 714](../SERVIDOR.md#consulta-de-informes-entrega-5) en una base desechable, y se ha [comprobado en la real](../SERVIDOR.md#en-la-base-real), solo con datos ficticios.
- **Objetivo:** recibir y guardar informes de forma fiable. Es el núcleo del servicio.
- **Tareas:** conectar la ruta de informes al guardado de la entrega 3, conflicto 409, hora efectiva, último estado y consulta desde la herramienta.
- **Aprenderás:** idempotencia, concurrencia y transacciones reales.
- **Criterios de aceptación:** veinte envíos simultáneos dejan un informe; un contenido distinto recibe 409; un informe atrasado no sustituye al último estado; un reloj adelantado no lo bloquea.

### Entrega 6. Fallos y límites

- **Estado:** **completada.** Los límites, los plazos y el formato de los errores se adelantaron en los bloques 2C, 2D y 4C. Se han añadido las pruebas de caída de la base y la descripción OpenAPI (D-52), sin cambiar el servicio, con [762 pruebas correctas de 762](../SERVIDOR.md#fallos-y-límites-entrega-6) y una comprobación manual en una base desechable. No se ha probado contra la base real, a propósito.
- **Objetivo:** comportarse bien cuando algo va mal.
- **Tareas:** límites de tamaño y frecuencia, tiempos máximos, formato de errores, registros sin secretos y descripción OpenAPI.
- **Aprenderás:** diferencia entre errores 4xx y 5xx, limitación de frecuencia y registros estructurados.
- **Criterios de aceptación:** detener PostgreSQL da 503 y el servicio se recupera sin intervención; cada código del [apartado 3](#respuestas-al-enviar-un-informe) tiene una prueba; ninguna respuesta revela detalles internos.

### Entrega 7. HTTPS

- **Estado:** **completada** (D-53), con [770 pruebas correctas de 770](../SERVIDOR.md#controles-de-seguridad-entrega-7), en bases desechables. El HTTPS ya estaba hecho; se han comprobado los [controles exigidos](SECURITY.md#controles-antes-de-recibir-informes), se ha corregido un defecto de la API y se ha añadido una comprobación automática de los contenedores. **No autoriza informes reales.**
- **Objetivo:** cifrar la comunicación y comprobar la identidad del servidor.
- **Cambio (D-43):** el HTTPS de desarrollo se adelanta a la entrega 4, sin Caddy. Aquí queda comprobar que se cumplen todos los controles exigidos antes de recibir informes reales.
- **Aprenderás:** TLS, certificados y confianza.
- **Criterios de aceptación:** un cliente que confía en el certificado conecta; otro que no confía, falla; solo hay un puerto publicado; se cumplen todos los controles que SECURITY.md exige antes de recibir informes.

### Entrega 8. Operación y validación técnica

- **Estado:** **completada en bases desechables** ([D-54](DECISIONS.md#d-54-conservación-copias-y-capacidad)), con [793 pruebas correctas de 793](../SERVIDOR.md#limpieza-copias-y-capacidad-entrega-8). `0006` y las copias llegaron a la base real en el [bloque 10C](../SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3); la limpieza no se ha usado en ella. **No autoriza informes reales.**
- **Objetivo:** mantener el servicio y medir cómo se comporta con carga. La compatibilidad básica ya está comprobada.
- **Tareas:** limpieza de datos antiguos mediante un comando, copia y restauración, simulador y medición de carga.
- **Aclaración (D-54):** otros documentos prometían para esta entrega una limpieza y unas copias «automáticas», y aquí se pedía un comando. Se resuelve así: **esta entrega aporta el comando y un script que no necesita a nadie delante; se ejecutan a mano.** Programarlos es parte de la entrega 10. No hace falta un worker.
- **Aprenderás:** retención, copias de seguridad, planes de consulta y medición.
- **Criterios de aceptación:** una copia se restaura en una base vacía y se comprueba; la limpieza conserva el último informe de cada equipo; se simulan 50 equipos con siete días de datos y se anotan memoria, espacio y tiempos. Los tres, cumplidos.

### Entrega 9. Envío desde el agente

- **Estado:** completada y [validada en PowerShell 5.1](../AGENTE-POWERSHELL.md#pruebas-del-envío-entrega-9), con informes ficticios ([D-50](DECISIONS.md#d-50-cola-y-envío-de-informes)). También validada en PowerShell 7.6.6, [contra una API imitada](../AGENTE-POWERSHELL.md#validación-del-envío-en-powershell-7) y [contra la real](../AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b) con una base desechable. Se adelantó a las entregas 5 a 8; que se completaron después. **No autoriza informes reales.**

- **Cambio (D-43):** el alta y la credencial protegida con DPAPI se adelantaron al bloque 4D, ya cerrado. Aquí quedaban la cola, los reintentos y el envío.

- **Objetivo:** conectar el agente real sin perder el modo local.
- **Tareas:** cola limitada, reintentos y envío manual. **Requiere autorización expresa para modificar el agente.**
- **Aprenderás:** clientes HTTP, colas en disco y protección de secretos en Windows.
- **Criterios de aceptación:** las pruebas actuales, 167 desde el bloque 4D, siguen pasando; sin alta no hay ningún envío; tras apagar y encender el servidor, los informes pendientes llegan una sola vez; un certificado no válido impide el envío.
- **Revisión de los criterios** (25 de diciembre de 2026): cumplidos.

  | Criterio | PowerShell 5.1 | PowerShell 7.6.6 |
  |---|---|---|
  | Las pruebas anteriores siguen pasando | Cumplido: 228 de 228 | Cumplido: 226 correctas, 2 omitidas justificadamente y 0 fallidas |
  | Sin alta no hay envío | Cumplido | Cumplido |
  | Tras apagar y encender el servidor, los pendientes llegan una sola vez | Cumplido, con la API real y una base desechable | Cumplido, primero con la API imitada y después con la API real y una base desechable |
  | Un certificado no válido impide el envío | Cumplido | Cumplido |

- **Fuera de estos criterios:** el recorrido [contra el servicio KERASS real](../AGENTE-POWERSHELL.md#validación-contra-el-kerass-real) está validado en PowerShell 5.1, con un informe ficticio. En la 7 [sigue pendiente](../AGENTE-POWERSHELL.md#qué-falta-por-probar-del-envío) y requiere autorización.

### Entrega 10. Laboratorio y ejecución programada

| Bloque | Contenido | Estado |
|---|---|---|
| 10A | [Operación](../SERVIDOR.md#operación): estado, avisos, mantenimiento cuando toca, instalador de su tarea y reinicio de la base y la API | Implementado y probado en entornos desechables, en PowerShell 5.1 y [7.6.6](../AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b) (D-55) |
| 10B | [Agente desatendido](../AGENTE-POWERSHELL.md#ejecución-automática): ronda única, limpieza, registro e instalador para `LocalService` | Implementado y probado en PowerShell 5.1 y [7.6.6](../AGENTE-POWERSHELL.md#compatibilidad-con-powershell-766-bloques-10a-y-10b) (D-55) |
| 10C | Activarlo en el KERASS real: `0006`, imágenes, reinicio y tarea | [Procedimiento](../SERVIDOR.md#activar-0006-y-volver-atrás) y vuelta atrás [ensayados en bases desechables](../SERVIDOR.md#activación-limpieza-y-recuperación-ensayo-de-10c). **Fases 1 a 3, [completadas](../SERVIDOR.md#activación-del-kerass-real-bloque-10c-fases-1-a-3):** copia, `0006`, imágenes y reinicio. La tarea de mantenimiento está [instalada](../SERVIDOR.md#instalación-de-la-tarea-de-mantenimiento), sin limpieza (D-56) |
| 10D | Laboratorio: red, certificado, instalación y 24 horas de funcionamiento | Sin autorizar. Exige decidir sobre los informes reales |

- **Objetivo:** probar el recorrido completo en otro equipo y sin intervención manual.
- **Tareas:** conectar el laboratorio, probar con PowerShell 5.1 y 7.6.6, crear la tarea programada con `LocalService` y documentar. También, programar en el servidor el [mantenimiento](../SERVIDOR.md#copias-de-seguridad): decidir la cuenta, que debe poder usar Docker, la frecuencia y cómo avisar de un fallo.
- **Aprenderás:** cuentas de servicio, tareas programadas, cortafuegos y redes virtuales.
- **Criterios de aceptación:** el cliente del laboratorio informa durante 24 horas; una parada del servidor no pierde informes; el fallo de DNS interno llega al servidor; se documenta lo que no se haya probado.

Con esto se cerraría el bloque 3A. Del 3B están aprobados 3B.1, 3B.2 y 3B.3; la [conexión con el LEVIAIR real](../INTEGRACION-LEVIAIR.md) está desconectada y en pausa. El 3B.2 ya ha verificado su API con una [copia aislada](../PRUEBA-LEVIAIR.md).

## 13. Dependencias y riesgos

### Dependencias con las fases anteriores

| Dependencia | Situación | Consecuencia |
|---|---|---|
| Contrato 1.0 | Existe en código, esquema, ejemplos y pruebas | Base de la entrega 2 |
| `installation_id` estable | Implementado | Se reutiliza en el alta |
| Cola y envío manual | Implementados en la entrega 9 | La ronda del bloque 10B los usa sin cambios |
| Tarea programada | La de mantenimiento, instalada; la del agente, solo preparada | Bloque 10D |
| **Red del laboratorio** | Aislada: **no llega al equipo anfitrión**, donde estaría Docker | La entrega 10 necesita otra conexión de red, que hay que diseñar y autorizar |
| PowerShell 7.6.6 | Instalada solo en el cliente del laboratorio; en el equipo de desarrollo se usó sin instalarla | Probada contra la API real con una base desechable; falta hacerlo contra el servicio KERASS real |
| Ejecución con `LocalService` | Nunca probada | Alguna comprobación puede carecer de permisos |
| Windows 11 | Sin validar (D-32) | 3A no cambia esa limitación |

### Riesgos

| Riesgo | Respuesta |
|---|---|
| Muchos conceptos nuevos a la vez: C#, SQL, Docker y TLS | Una entrega introduce pocos cada vez; no se avanza sin entender la anterior |
| Esquema y validador se separan con el tiempo | La misma colección de ejemplos para ambos |
| El esquema rechaza informes reales | Se deriva del agente y se prueba con su salida real |
| Memoria: 16 GB para Docker y máquinas virtuales | Límites por contenedor; máquinas virtuales apagadas si no se usan, y sin LEVIAIR a la vez |
| Error en RLS que mezcle organizaciones | Pruebas que intentan saltárselo con la cuenta real de la API |
| Credencial robada de un equipo | Solo afecta a ese equipo; se revoca |
| Informes reales o secretos en el repositorio público | Datos ficticios, `.gitignore` y revisión antes de cada commit |
| Imágenes y bibliotecas con fallos de seguridad | Pocas dependencias, versiones fijadas y revisión periódica |
| Un solo servidor | Asumido en el laboratorio; la cola del agente cubre paradas cortas |

## 14. Decisiones

### Aprobadas el 24 de diciembre de 2026

| N.º | Decisión | Resultado |
|---|---|---|
| P-1 | Dividir la fase 3 en 3A y 3B | Aprobada (D-34): solo es organización interna |
| P-2 | ASP.NET Core y .NET 10 (D-06) | Aprobada; [compatibilidad básica comprobada](#prueba-en-marcha-de-net-10-y-postgresql-18) |
| P-3 | PostgreSQL 18 (D-07) | Aprobada; [compatibilidad básica comprobada](#prueba-en-marcha-de-net-10-y-postgresql-18) |
| P-4 | Docker Compose (D-15) | Aprobada; sin máquinas virtuales encendidas innecesariamente |
| P-5 | SDK en contenedor o instalado en Windows | Aprobado en contenedor (D-35) |
| P-6 | Monolito modular (D-01), sin worker en 3A | Aprobada; sin servicios adicionales hasta que hagan falta |
| P-7 | Descargar las imágenes oficiales y los paquetes de cada entrega | Aprobado: autorización entrega por entrega, con lista previa (D-36) |
| P-8 | Biblioteca de JSON Schema para las pruebas | Aprobada: `JsonSchema.Net` 8.0.5, solo para pruebas (D-37) |
| P-9 | Entity Framework Core o solo SQL | Aprobado solo SQL, con `Npgsql` (D-42) |
| P-10 | Organizaciones y RLS desde el principio (D-12) | Aprobada (D-42) |
| P-11 | Credencial por agente (D-11) y administración solo por consola | Aprobada (D-43) |
| P-12 | Identificadores aleatorios (D-20) | Aprobada (D-42) |
| P-13 | Registro contra duplicados (D-22), sin particiones | Aprobado en la misma tabla de informes (D-42) |
| P-14 | Confiar en la autoridad certificadora local | Aprobado de otra forma (D-43): sin autoridad, solo un certificado de desarrollo para el usuario actual y con autorización previa |

### Pendientes, cada una antes de su entrega

| N.º | Decisión | Antes de | Recomendación |
|---|---|---|---|
| P-15 | Plazos de conservación | Entrega 8 | Los del apartado 7. **Aprobados en [D-54](DECISIONS.md#d-54-conservación-copias-y-capacidad)** para informes y auditoría |
| P-16 | Modificar el agente: envío (D-02) y cola (D-21) | Entrega 9 | Módulo separado y desactivado por defecto. **Aprobada en [D-50](DECISIONS.md#d-50-cola-y-envío-de-informes)** |
| P-17 | Cómo conectar el laboratorio con el servidor | Entrega 10 | Estudiar una red interna de Hyper-V limitada a un puerto |
| P-18 | Declarar en el informe si la red está aislada | Bloque 3B | Campo opcional en una versión 1.1 |

El reparto de reglas entre agente y servidor (D-09) tampoco hace falta en 3A: se decidiría en 3B.
