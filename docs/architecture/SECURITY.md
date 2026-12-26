# Modelo de seguridad

> **Estado: diseño, con una parte implementada en la fase 1.** El agente local ya aplica el filtro de privacidad, el identificador aleatorio, la validación de la configuración y la ausencia de ejecución de texto. En el servicio están implementados HTTPS, el aislamiento por filas, las credenciales por equipo, su revocación y los límites ([guía](../SERVIDOR.md)). Los [controles exigidos antes de recibir informes](#controles-antes-de-recibir-informes) están comprobados (D-53), y la limpieza y las copias, implementadas y disponibles en el entorno real, sin programar (D-54). En el agente, el alta y la [credencial protegida](../AGENTE-POWERSHELL.md#cómo-se-protege-la-credencial) (bloque 4D). Lo relativo al panel y a las reparaciones es **diseño futuro**. Están **aprobados** la privacidad (D-19) y los requisitos de identidad estable (R-2), recuperación segura (R-5), ausencia de comandos arbitrarios (R-6) y límites de las reparaciones (R-7). Los mecanismos concretos son **recomendaciones**. El detalle está en [DECISIONS.md](DECISIONS.md). Este documento no sustituye a una revisión de seguridad antes de un uso real.

KERASS es un objetivo atractivo: quien controle un sistema capaz de actuar sobre muchos equipos podría controlarlos todos. Por eso las reparaciones llegan tarde en el plan y con barreras independientes.

## 1. Límites de confianza

```mermaid
flowchart LR
    subgraph Z1["Zona 1: equipo, no fiable"]
        AG["Agente"]
        EX["Ejecutor con privilegios<br/>FASE 4"]
    end
    subgraph Z2["Zona 2: navegador, no fiable"]
        UI["Panel"]
    end
    subgraph Z3["Zona 3: servidor"]
        API["API"]
        WK["Worker"]
        DB[("PostgreSQL")]
        SG["Firmante de ordenes<br/>FASE 4"]
    end
    subgraph Z4["Zona 4: terceros"]
        EXT["ITSM e IA"]
    end
    AG -->|"L1"| API
    UI -->|"L2"| API
    API --> DB
    WK --> DB
    WK -->|"L3"| EXT
    AG -->|"L4"| EX
    SG -.->|"firma verificada por"| EX
```

| Límite | Suposición | Control principal |
|---|---|---|
| L1. Agente a servidor | Un equipo puede estar comprometido y mentir | Identidad propia, validación estricta, límites de tamaño y frecuencia |
| L2. Navegador a servidor | Toda petición puede estar manipulada | Sesión, permisos y organización comprobados en el servidor |
| L3. Servidor a terceros | El tercero puede fallar o filtrar datos | Datos mínimos, credencial limitada, respuestas no fiables |
| L4. Agente a ejecutor | El agente puede estar comprometido | El ejecutor verifica la firma por su cuenta |

**Límite asumido:** un administrador local, o un atacante con esos permisos, puede leer la credencial del agente y falsear los datos de **ese** equipo. El objetivo es que no pueda afectar a otros.

## 2. Amenazas principales

| Amenaza | Mitigación propuesta |
|---|---|
| Agente falso | Alta con token de un solo uso y corta duración |
| Suplantar a otro equipo | Credencial única; la identidad nunca se toma del informe |
| Repetir o alterar informes ya enviados | Registro de recepción con `report_id` único por equipo y huella del contenido |
| Filtrar datos personales | Lista de campos permitidos en el agente; el servidor rechazará los informes con campos desconocidos (D-37) |
| Ejecutar código enviado como configuración | Configuración limitada a datos validados; sin intérpretes de comandos |
| Informes enormes o masivos | Límites de tamaño, descompresión y frecuencia |
| Código malicioso en datos (XSS) | Escapado en el panel y política CSP |
| Ver datos de otra organización | Filtro en la aplicación y RLS en la base de datos |
| Modificar los scripts del agente | Carpeta escribible solo por administradores, y firma |
| Servidor comprometido que ordena acciones | Catálogo local cerrado, firma, caducidad e interruptor general |
| Robo de la cuenta de un aprobador | MFA, reautenticación y doble persona en riesgo alto |
| Instrucciones ocultas para la IA | La IA no aprueba ni ejecuta; su salida se valida |
| Actualización maliciosa | Firma, versiones crecientes y despliegue gradual |

La [política de ejecución de PowerShell](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.core/about/about_execution_policies?view=powershell-7.6) **no es una barrera de seguridad**: evita errores, no a un atacante. La protección real son los permisos de archivos, la cuenta usada y, en empresas, App Control.

### Sin comandos arbitrarios

**Aprobado (R-6): el agente no ejecuta comandos arbitrarios recibidos del servidor, en ninguna fase.** Si lo hiciera, quien comprometiera el servidor controlaría todos los equipos.

Hoy el agente solo lee su configuración local, y del servidor solo acepta la credencial del alta, que se guarda como dato. En el futuro, el servidor solo podrá enviar dos tipos de mensaje:

| Mensaje | Contenido permitido | Desde |
|---|---|---|
| Configuración | Intervalos, umbrales, servicios vigilados y nombres de prueba | Fase 3 |
| Orden de reparación | Identificador de una acción del catálogo local y sus parámetros permitidos | Fase 4 |

Para cumplirlo se recomienda:

- No interpretar nunca un texto recibido como código. En PowerShell, esto descarta `Invoke-Expression`, los bloques de código creados a partir de texto y la descarga de scripts o módulos.
- Validar tipo, rango, longitud y cantidad de cada valor. Un nombre de servicio se compara como dato; no se inserta en un comando.
- Limitar cuántos destinos de red puede probar el agente, para que no sirva para explorar la red.
- Rechazar la configuración completa si algo no es válido y conservar la anterior.
- Añadir una prueba automática que busque esas construcciones prohibidas.

## 3. Identidad de los agentes

### Identificación del equipo

**Aprobado (R-2):** la identificación es estable y no depende de datos personales. Se recomiendan dos identificadores aleatorios:

| Identificador | Quién lo crea | Para qué sirve | Cuándo cambia |
|---|---|---|---|
| `installation_id` | El agente, la primera vez | Distinguir una instalación, incluso sin servidor, como en la fase 1 | Al reinstalar |
| `device_id` | El servidor, en el alta | Identificar el equipo y su historial | Nunca |

- El **identificador** dice quién es el equipo; la **credencial** lo demuestra. Conocer el primero no da acceso.
- Se descartan el nombre del equipo, la dirección MAC, el número de serie y el SID, también convertidos en *hash*: un *hash* de un dato predecible se puede averiguar probando valores.
- El nombre que ve el técnico es un **alias** asignado en el panel. Conviene que describa el puesto («Recepción 2») y no a la persona.
- **Al reinstalar**, un administrador emite un token de alta vinculado a la ficha existente. Se conserva el `device_id` y se revoca la credencial anterior.
- **Al clonar un equipo** ya dado de alta, ambos compartirían identidad y no siempre sería detectable. El agente debe darse de alta después de clonar, no antes.


### Alta

```mermaid
sequenceDiagram
    participant AD as Administrador
    participant S as Servidor
    participant A as Agente
    AD->>S: Solicita un token de alta
    S-->>AD: Token de un solo uso y corta duracion
    AD->>A: Instala con el token
    A->>S: Presenta el token
    S->>S: Valida y consume el token
    S->>S: Asocia installation_id y device_id
    S-->>A: Credencial propia
    S->>S: Registra el alta en la auditoria
```

> Diseño aprobado para la fase 3 en [D-43](DECISIONS.md#d-43-identidad-y-credenciales-de-los-equipos): el código dura **15 minutos** y pertenece a una organización y a una ficha de equipo.

El token pertenece a una organización y caduca (propuesta inicial: 1 hora). No debería pasarse como argumento de un comando, porque quedaría en registros.

### Credencial

| Opción | A favor | En contra |
|---|---|---|
| Clave común para todos | Muy simple | Una filtración compromete todo. **Descartada** |
| **Secreto aleatorio por agente** | Simple, revocable individualmente | Si se copia, sirve desde otro equipo |
| JWT de larga duración | Estándar | Difícil de revocar; no mejora lo anterior |
| **Certificado por agente (mTLS)** | La clave privada no viaja; puede protegerse en el almacén de Windows | Requiere autoridad certificadora, renovación y revocación |

**Propuesta por etapas:**

1. **Al crear el servicio central (fase 3):** secreto aleatorio de 256 bits por agente, enviado solo por TLS. El servidor guarda únicamente su hash.
2. **Antes de la fase 4 o de cualquier uso real:** certificado por agente con mTLS.

La primera etapa es aceptable porque hasta entonces robar una credencial permite falsear informes de un equipo, no ejecutar acciones. Con ASP.NET Core, si el proxy termina la conexión TLS debe [reenviar el certificado en una cabecera](https://learn.microsoft.com/en-us/aspnet/core/security/authentication/certauth?view=aspnetcore-10.0). El proxy tendrá que eliminar cualquier cabecera igual que llegue de fuera y la API aceptarla solo desde él.

### Autorización

Si el `installation_id` de un informe no coincide con el asociado a la credencial, se rechaza con 403.

Un agente solo puede enviar sus informes, leer su configuración, recoger sus órdenes y comunicar sus resultados. No puede consultar otros equipos, ni siquiera de su organización. Revocarlo tiene efecto en la siguiente petición.

## 4. Usuarios del panel

| Rol | Consultar | Gestionar incidencias | Solicitar acciones | Aprobar acciones | Administrar |
|---|:-:|:-:|:-:|:-:|:-:|
| Lector | Sí | | | | |
| Técnico | Sí | Sí | Sí | | |
| Aprobador | Sí | Sí | Sí | Sí | |
| Administrador | Sí | Sí | | | Sí |

- Administrar no incluye aprobar: se asigna aparte y queda registrado.
- Sesión en cookie `HttpOnly`, `Secure` y `SameSite`, con protección CSRF.
- Se usarían los mecanismos de ASP.NET Core Identity, sin criptografía propia.
- MFA obligatorio para aprobadores y administradores antes de la fase 4.
- El inicio de sesión corporativo mediante OpenID Connect se valoraría más adelante.

## 5. Comunicaciones y secretos

**Comunicaciones**

- TLS 1.2 como mínimo y 1.3 cuando esté disponible. Implementado, y [probado](../SERVIDOR.md#controles-de-seguridad-entrega-7) que 1.0 y 1.1 se rechazan.
- El agente valida siempre el certificado. **No existirá una opción para ignorar errores**, tampoco en desarrollo: se usa un certificado propio en el que Windows confía (D-43).
- PostgreSQL no se expone fuera de la red interna. Lo vigila [`Test-KerassDeployment.ps1`](../SERVIDOR.md#comprobar-la-configuración).

**Secretos**

| Secreto | Dónde |
|---|---|
| Credencial del agente | Cifrada con DPAPI y con permisos solo para su cuenta. Implementado en el bloque 4D |
| Contraseñas de base de datos y claves de integración | Desarrollo: archivo `.env` excluido de Git. Uso real: gestor de secretos |
| Clave de firma de órdenes (fase 4) | Separada de la API y de la base de datos |
| Clave de firma de versiones | Fuera del servidor de KERASS |

DPAPI en ámbito de máquina permitiría descifrar a cualquier proceso local; por eso se usa el ligado a la cuenta del agente, junto con permisos de archivo. No protege de otro programa que use esa misma cuenta.

Ningún secreto se escribe en registros, informes ni en Git. Los errores usan códigos propios, porque los mensajes originales pueden contener rutas o credenciales. El repositorio es público: el análisis de secretos de GitHub y el bloqueo al subirlos están activados (comprobado el 25 de diciembre de 2026).

## 6. Aislamiento entre organizaciones

Aunque al principio exista una sola organización, todas las tablas de datos llevarían `organization_id` desde el primer día. Añadirlo después sería costoso y arriesgado.

Dos barreras:

1. **Aplicación:** la organización sale de la sesión o del agente, nunca de un parámetro enviado por el cliente.
2. **PostgreSQL:** seguridad por filas (RLS), que actúa si se olvida un filtro.

Detalles que hay que respetar, según la [documentación de PostgreSQL](https://www.postgresql.org/docs/current/ddl-rowsecurity.html):

- Los superusuarios y los roles con `BYPASSRLS` se saltan siempre las políticas; el dueño de la tabla también, salvo con `FORCE ROW LEVEL SECURITY`. La aplicación usaría una cuenta que no sea ninguna de ellas.
- Las comprobaciones de clave foránea no pasan por RLS. Las relaciones incluirían la organización en la clave.
- La organización se fija por transacción, para que no se filtre a otra petición al reutilizar conexiones.

El worker respeta el mismo límite. Una base de datos por organización daría más aislamiento, pero multiplicaría la operación; se reconsideraría ante un requisito concreto.

Los equipos no se comunican entre sí a través de KERASS.

## 7. Órdenes de reparación (fase 4)

**Ninguna reparación se ejecuta sin la aprobación explícita de una persona para ese caso concreto.** El flujo está en [OVERVIEW.md](OVERVIEW.md#modelo-de-aprobación).

Cada orden tiene cuatro límites **aprobados** (R-7):

| Límite | Significado |
|---|---|
| Equipo | Solo sirve en un equipo concreto |
| Acción | Una acción del catálogo, con parámetros exactos |
| Caducidad | Pasado el plazo deja de ser válida (recomendado: 30 minutos) |
| Aprobación | Una persona autorizada la aprobó expresamente |

El mecanismo recomendado es la firma digital: permite al equipo comprobar quién emitió la orden y que nadie la modificó. Una orden firmada contiene: identificador único, organización, equipo, acción y versión, parámetros exactos, aprobación asociada y caducidad.

Antes de ejecutar, el ejecutor comprueba todo lo siguiente y rechaza la orden si algo falla:

1. La firma es válida.
2. La orden es para este equipo.
3. No ha caducado. Si el reloj del equipo es claramente incorrecto, se rechaza.
4. No se ha usado antes, aunque el equipo se haya reiniciado.
5. La acción y su versión existen en el catálogo local.
6. Los parámetros están permitidos.

**Riesgo que permanece:** si un atacante controla el servidor y también el firmante, podría emitir órdenes válidas. El catálogo cerrado limita el daño a esas acciones. Reducirlo más exigiría que cada aprobador firmara con una clave propia, por ejemplo una llave de seguridad. Queda como decisión abierta para la fase 4.

## 8. Auditoría

> Para la fase 3, [D-44](DECISIONS.md#d-44-base-de-datos-de-identidad-y-herramienta-administrativa) aprueba una versión más sencilla, ya implementada: la cuenta usada, sin persona ni IP; solo operaciones completadas; entradas inmutables y conservadas 1 año.

Se registrarían altas y revocaciones de agentes, inicios de sesión, cambios de permisos y configuración, cambios de reglas, y todo el ciclo de las acciones, incluidos rechazos.

Cada entrada incluye quién, qué, sobre qué, cuándo, desde dónde y con qué resultado, sin secretos.

- La cuenta de la aplicación podría **añadir** entradas, pero no modificarlas ni borrarlas.
- En las acciones hay dos registros independientes: el servidor y el Visor de eventos del equipo.
- Un administrador de la base de datos aún podría alterarla. Para un uso real habría que enviar una copia a otro sistema.

La auditoría es distinta de los registros técnicos: la primera explica quién hizo qué; los segundos, por qué falló algo.

## 9. Actualización de los agentes

| Etapa | Método |
|---|---|
| Agente PowerShell | Actualización manual por un administrador |
| Uso con varios equipos | Paquete firmado distribuido con las herramientas de la organización |
| Futuro | Actualización automática, solo tras un diseño específico |

Un actualizador automático es, en la práctica, ejecución remota de código con privilegios. No se incluiría hasta cumplir:

- Firma verificada en el equipo, con una clave ausente del servidor.
- Rechazo de versiones anteriores y de información caducada.
- Despliegue gradual: un equipo de prueba, un grupo pequeño y después el resto.
- Vuelta controlada a la versión anterior si el nuevo agente no comunica.

[The Update Framework](https://theupdateframework.io/specification) describe estas protecciones y sería la referencia; se usaría una implementación existente.

**Firma de código:** un certificado autofirmado sirve para el laboratorio, pero no genera confianza en otros equipos. Artifact Signing de Microsoft cuesta desde 9,99 USD al mes; su [guía](https://learn.microsoft.com/azure/trusted-signing/quickstart) limita la modalidad para particulares a Estados Unidos y Canadá. Hay que confirmar las condiciones cuando se necesite.

## 10. Controles mínimos por etapa

| Antes de | Debe existir |
|---|---|
| Generar informes (fase 1) | Lista de campos permitidos, prueba de privacidad y ausencia de ejecución de texto. **Implementado** |
| Montar el laboratorio (fase 2) | Red aislada, datos ficticios y contraseñas exclusivas del laboratorio |
| Recibir informes (fase 3) | TLS, credencial por agente, validación, control de duplicados, límites y aislamiento probado. **[Implementados y comprobados](#controles-antes-de-recibir-informes)** con datos ficticios. Los informes reales siguen sin autorizarse |
| Publicar el panel (sin fase asignada) | Sesiones seguras, roles, CSRF y auditoría |
| Conectar un ITSM (fase 3) | Credencial mínima y datos revisados. Los datos ya están [limitados](../SERVIDOR.md#tickets) y probados con una [copia de LEVIAIR](../PRUEBA-LEVIAIR.md), con una cuenta de rol mínimo. La cuenta real se usó en 3B.3 con un único ticket ficticio; el [proxy y las pausas](../INTEGRACION-LEVIAIR.md#seguridad) están implementados, y la conexión, desconectada y en pausa |
| Ejecutar acciones (fase 4) | mTLS, MFA, ejecutor separado, firma, interruptor general y revisión específica |
| Usar IA (fase 5) | Depuración de datos y decisión sobre qué puede salir de la organización |
| Uso en una empresa real | Revisión externa, copias de seguridad probadas y análisis de privacidad |

### Controles antes de recibir informes

Revisados en la entrega 7 ([D-53](DECISIONS.md#d-53-controles-de-seguridad-antes-de-recibir-informes)). «Desechable» es una base temporal de pruebas; «real», el servicio del usuario, siempre con datos ficticios.

| Control | Cómo se cumple | Probado en | Límite conocido |
|---|---|---|---|
| TLS | Solo HTTPS, 1.2 y 1.3. El agente rechaza otro certificado u otro nombre | Ambos; el rechazo de versiones antiguas, solo en desechable | El certificado caduca el 24 de diciembre de 2027, sin aviso |
| Credencial por agente | Alta con código de un solo uso y 15 minutos. Solo hashes en la base y DPAPI en el equipo. Revocar surte efecto en la siguiente petición | Ambos | Una credencial robada sirve hasta revocarla. Otro programa de la misma cuenta de Windows puede leerla |
| Validación | Contrato y límites, sin repetir valores recibidos en los errores | Desechable; en la real, solo informes válidos | — |
| Control de duplicados | Un informe por equipo e identificador, también tras una caída | Ambos; las caídas, solo en desechable | — |
| Límites | Tamaño, tiempo y cupos | Desechable | Los cupos se reinician con la API |
| Aislamiento | RLS forzado en todas las tablas con datos | Desechable | En la base real solo hay una organización |
| Un solo puerto publicado | `127.0.0.1:5443`; la base, ninguno | Archivos, de forma automática; en la real, a mano | No se vigilan los contenedores en marcha |

**Cumplirlos no autoriza a recibir informes reales.** Esa decisión es aparte. La entrega 8 ya aporta la limpieza y las copias, disponibles en el entorno real desde el bloque 10C, con las copias programadas; la limpieza no se ha usado en él.

### Ejecución desatendida

Implementada en los bloques 10A y 10B ([D-55](DECISIONS.md#d-55-estado-mantenimiento-programado-y-agente-desatendido)), **sin instalar**.

| Riesgo | Protección | Límite conocido |
|---|---|---|
| Que otra cuenta cambie lo que ejecuta la tarea | El agente va en `Program Files`, y su instalador se niega si otras cuentas pueden modificar esa carpeta. El de mantenimiento, si pueden modificar los scripts del repositorio | Se comprueba al instalar, no después. El del agente no comprueba la carpeta de origen: hay que instalarlo desde una de confianza |
| Que una carpeta preparada por otro reciba la credencial | Los datos van en una carpeta protegida; una anterior con otros permisos se rechaza | — |
| Demasiados permisos | `LocalService` para el agente; cuenta del usuario sin elevar para el mantenimiento | `LocalService` la comparten otros servicios de Windows |
| Contraseñas guardadas | Ninguna de las dos tareas usa contraseña | El mantenimiento necesita la sesión iniciada |
| Código de alta visible | Va en un archivo protegido que se borra al leerlo, nunca en la orden | Un administrador podría leerlo en ese instante |
| Secretos en los registros | Solo admiten fechas, cifras y palabras previstas | — |
| Migrar al arrancar | Ninguna ruta de arranque ejecuta `migrate` | `docker compose up` sí lo hace: no se debe usar |

### Conservación y copias

Implementadas en la entrega 8 ([D-54](DECISIONS.md#d-54-conservación-copias-y-capacidad)) y probadas solo en bases desechables.

| Riesgo | Protección | Límite conocido |
|---|---|---|
| Borrar de más por un error | Los plazos y el último informe de cada equipo los protege PostgreSQL, no la herramienta | Quien controle la cuenta propietaria o `postgres` puede cambiarlos |
| Alterar la auditoría | Solo se pueden borrar entradas de más de un año; ninguna se puede cambiar | El mismo |
| Una API atacada que borra datos | Su cuenta no tiene permiso para borrar | — |
| Limpiar sin poder volver atrás | El script limpia solo tras restaurar la copia y compararla | `data clean` a mano no exige una copia |
| Copia cortada o alterada | Huella SHA-256 y restauración completa | La huella está junto a la copia: detecta daños, no a quien cambie las dos |
| Que alguien lea una copia | Carpeta limitada al usuario, los administradores y el sistema, y fuera del repositorio | **Sin cifrar.** Los programas de esa cuenta pueden leerlas |
| Perder el disco | Ninguna | Las copias están en el mismo disco. Hace falta otra fuera antes de un uso real |
