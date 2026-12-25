# Agente de Windows

> **Estado: fase 1 implementada en su primera versión; el resto es diseño.** Funciona el agente PowerShell local, probado solo en Windows 10, con PowerShell 5.1 y 7.6.6; la validación en Windows 11 está aplazada (D-32). También está implementada el alta en el servicio central con credencial protegida (bloque 4D, D-49), validada en PowerShell 5.1 y, contra una API imitada, en la 7.6.6; y la cola con envío manual (entrega 9, D-50), validados con informes ficticios en PowerShell 5.1, también contra el KERASS real, y, contra una API imitada, en la 7.6.6. La ronda automática y el instalador de su tarea están implementados y probados en PowerShell 5.1 (bloque 10B, D-55), **sin instalar**. El servicio .NET y el ejecutor **no existen**. El comportamiento real está en la [guía del agente](../AGENTE-POWERSHELL.md). Están **aprobados** las dos etapas (D-03), la compatibilidad con PowerShell 5.1 y 7 (D-04), los sistemas operativos (D-17), el alcance inicial (D-18), la privacidad (D-19), las decisiones posteriores (D-24 a D-28 y D-30 a D-33) y los requisitos R-1 a R-7. El resto son **recomendaciones**. El detalle está en [DECISIONS.md](DECISIONS.md).

## 1. Responsabilidades

**Hace hoy:** leer el estado del equipo, aplicar reglas simples y guardar un informe local. Aparte, [darse de alta](../AGENTE-POWERSHELL.md#alta-en-el-servicio-central) en el servicio central, guardar informes en una cola temporal y [enviarlos](../AGENTE-POWERSHELL.md#envío-de-informes), solo cuando una persona lo pide.

**Hará más adelante:** hacerlo de forma programada. La [ronda y su instalador](../AGENTE-POWERSHELL.md#ejecución-automática) están preparados, pero no instalados (bloque 10B).

**No hace:** abrir puertos, recibir scripts, ejecutar comandos enviados por el servidor, modificar el equipo, leer documentos ni capturar pantalla o teclado.

La elección de tecnología se explica en [TECHNOLOGY-STACK.md](TECHNOLOGY-STACK.md#2-agente-de-windows).

## 2. Evolución y plataformas

| Etapa | Forma | Cuenta recomendada | Salida |
|---|---|---|---|
| Fase 1, implementada | Agente PowerShell ejecutado a mano | Usuario actual, sin elevar | Archivo JSON local |
| Fase 3, al existir el servicio central | El mismo agente en una tarea programada | `LocalService` | HTTPS al servidor |
| Fase 4 | Servicio .NET y ejecutor separado | Cuenta virtual del servicio; el ejecutor, `LocalSystem` | HTTPS y órdenes firmadas |

La tarea programada se instalaría con permisos de administrador, pero se **ejecutaría** sin ellos.

`LocalService` es una cuenta de Windows con pocos permisos. Microsoft la recomienda frente a `LocalSystem`, que tiene [privilegios muy amplios](https://learn.microsoft.com/en-us/windows/win32/services/localsystem-account). Como la comparten otros servicios, el servicio definitivo usaría una cuenta virtual propia.

| Sistema | Nivel | Significado |
|---|---|---|
| **Windows 11** | Principal | Todo debe funcionar y probarse aquí |
| **Windows 10 22H2** | Heredado y limitado, no recomendado | Solo el agente PowerShell; un fallo exclusivo de este sistema no detiene el proyecto |
| Otros | No admitidos | Sin pruebas ni compromiso |

## 3. Diseño interno

```mermaid
flowchart LR
    PL["Planificador"] --> RC["Recopiladores<br/>uno por area"]
    RC --> NM["Normalizador<br/>filtro de privacidad"]
    NM --> RG["Reglas simples"]
    RG --> IN["Informe JSON"]
    IN --> CL[("Cola local")]
    CL --> EN["Emisor HTTPS<br/>desde la fase 3"]
```

La cola y el emisor están implementados desde la entrega 9, pero son opcionales y se usan a mano. Sin `-Queue`, el informe termina en un archivo local. El planificador no existe.

- **Un recopilador por área**, independiente y con límite de tiempo.
- **El normalizador usa una lista de campos permitidos.** Copia solo los campos previstos; todo lo demás se pierde. Es más seguro que intentar borrar los campos peligrosos, porque un dato nuevo queda excluido por defecto.
- **Las reglas no leen el sistema**: reciben datos y devuelven hallazgos. Así se prueban sin averiar un equipo.
- **La configuración son datos** (intervalos y umbrales) validados contra límites locales. Nunca contiene código.
- **Poco consumo:** el objetivo inicial es que una ronda termine en menos de 30 segundos y use poca CPU. Habrá que medirlo.

## 4. Qué se recopila

### Primera versión (implementada)

Antes de programar el agente se probó la lectura en un equipo real: Windows 10 Pro 22H2, PowerShell 5.1.19041.6456 (Desktop), usuario interactivo **sin elevar**, el 23 de diciembre de 2026.

> Es un solo equipo, una sola cuenta y la plataforma heredada. El agente se ha probado después en ese mismo equipo y en un [cliente del laboratorio](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2), también con PowerShell 7.6.6. Falta comprobarlo en Windows 11 y con `LocalService`.

| Área | Qué se obtiene | Fuente prevista | Prueba de lectura |
|---|---|---|---|
| CPU | Uso medio y máximo de varias muestras | Clases de rendimiento de CIM | Funciona |
| RAM | Total y disponible | `Win32_OperatingSystem` | Funciona |
| Disco | Tamaño y espacio libre de unidades locales | `Win32_LogicalDisk` | Funciona |
| Disco | Salud general | `MSFT_PhysicalDisk` (CIM) | Funciona |
| Servicios | Estado y tipo de inicio de una lista vigilada | `Win32_Service` | Funciona |
| Conectividad | Adaptador activo, dirección válida y puerta de enlace | Clases de red de CIM y ping a la puerta de enlace | Funciona, incluida la respuesta de la puerta de enlace |
| Conectividad | Nivel de conexión que indica Windows. Sustituye a la prueba HTTPS del diseño | Perfil de conexión de CIM | Funciona |
| DNS | Si resuelve los nombres de prueba y cuánto tarda | `Resolve-DnsName` | Funciona |

CIM es la interfaz estándar de Windows para consultar información del sistema.

Con una ejecución programada, la salud del disco se consultaría cada hora y el resto cada 5 minutos. Hoy se mide todo en cada ejecución manual.

### Versiones posteriores

Fuera del alcance aprobado. Se listan para no perder lo aprendido.

| Indicador | Lectura sin elevar |
|---|---|
| Eventos de Sistema y Aplicación, **solo metadatos** | Funciona |
| Parches (`Get-HotFix`) e historial de Windows Update | Funciona; `Get-HotFix` da una lista parcial |
| Reinicio pendiente | Se pudo consultar una de las claves del registro |
| Estado de Defender | Funciona |
| Fiabilidad del disco, SMART y temperatura | Acceso denegado |
| BitLocker y arranque seguro | Acceso denegado |
| TPM | Mensaje de falta de privilegios |

Para los que exigen privilegios, la opción sería un componente elevado que ofreciera **solo lecturas concretas**, nunca elevar todo el agente. El registro de eventos de Seguridad queda excluido: contiene datos sensibles y no es necesario.

Instalar el agente y casi cualquier reparación también requieren privilegios.

## 5. Lecciones de las pruebas

1. **La ausencia de error no significa éxito.** `Get-Tpm` sin elevar no produjo una excepción: devolvió un texto que decía que faltaban privilegios. El recopilador debe validar el tipo del resultado.
2. **Una sola lectura de CPU engaña.** Dos clases de CIM consultadas casi seguidas dieron 83 % y 28 %. Hay que tomar varias muestras de una única fuente.
3. **Los mensajes dependen del idioma.** En un Windows en español los errores llegan en español. Se usan códigos y tipos de excepción, no textos.

### Diferencias entre PowerShell 5.1 y 7

Son la razón de probar en ambas versiones. El agente y sus [pruebas automáticas](../AGENTE-POWERSHELL.md#pruebas-automáticas-finales-de-la-fase-2) se han ejecutado en ambas. Afectan sobre todo al JSON:

| Diferencia | Riesgo | Prevención |
|---|---|---|
| `ConvertTo-Json` profundiza dos niveles por defecto | Datos convertidos en texto sin sentido | Indicar siempre la profundidad |
| Las fechas se convierten de forma distinta | Dos formatos para el mismo dato | Convertirlas antes a texto UTC |
| Una lista de un elemento puede convertirse en un objeto | El servidor rechaza el informe | Forzar listas y probar con uno y cero elementos |
| Codificación de archivos por defecto | Tildes dañadas o marca inicial (BOM) | Escribir siempre UTF-8 sin BOM |
| `Test-Json` no existe en 5.1 | No se puede validar el esquema allí | Generar el informe en 5.1 y validarlo con la 7 en las pruebas |
| `Get-WmiObject` no existe en 7 | El agente falla | Usar `Get-CimInstance` |
| Versión de TLS negociada en 5.1 | Conexión rechazada | Asegurar TLS 1.2 o superior |

## 6. Reglas de la primera versión

Los umbrales son valores de partida. La lista exacta de reglas implementadas está en la [guía del agente](../AGENTE-POWERSHELL.md#cómo-interpreta-los-resultados).

| Regla | Condición | Dónde se evalúa | Estado |
|---|---|---|---|
| Poco espacio | Menos del 10 % libre: aviso; menos del 5 %: crítico | Agente | Implementada |
| Poca memoria | Menos del 10 % disponible: aviso; menos del 5 %: crítico | Agente | Implementada; no estaba en el diseño |
| Disco no saludable | Windows indica aviso o fallo | Agente | Implementada |
| Servicio detenido | Servicio de la lista vigilada, automático y parado | Agente | Implementada |
| Fallo de red | Sin conexión, sin dirección válida o sin Internet según Windows, si se esperaba | Agente | Implementada |
| Fallo de DNS | No resuelve alguno o ninguno de los nombres de prueba, distinguiendo internos y externos (D-31) | Agente | Implementada |
| CPU o RAM altas | Más del 90 % en 3 informes seguidos | Servidor | Futura; requiere servidor central |
| Sin comunicación | 3 informes perdidos | Servidor | Futura; requiere servidor central |

El diseño no preveía avisos de CPU ni de RAM hasta tener historial, porque una sola medición no distingue un pico normal de un problema. **El agente actual sí avisa de RAM baja** y solo mide la CPU. Este comportamiento [está aprobado](DECISIONS.md#d-24-avisos-de-ram-con-una-sola-medición), aceptando que un pico temporal puede dar algún aviso.

No todo servicio automático parado es un fallo: algunos terminan al acabar su trabajo. Por eso se usa una lista vigilada. Los discos muy grandes pueden requerir umbrales en GB además del porcentaje.

## 7. Privacidad

**Excluido por decisión aprobada (D-19):** nombres de usuario, líneas de comandos y contenido completo de los eventos de Windows.

Algunos datos personales aparecen donde no se esperan. La aplicación recomendada de la decisión es:

| Origen | Se envía | No se envía |
|---|---|---|
| Servicios | Nombre técnico, estado y tipo de inicio | Ruta del ejecutable (contiene la línea de comandos) y cuenta con la que se ejecuta (puede ser un usuario) |
| Disco | Letra, tamaño, espacio libre y salud | Etiqueta del volumen, número de serie, unidades de red y nombres de archivos |
| Red | Tipo de adaptador, si hay dirección válida y resultados de las pruebas | Direcciones MAC e IP, nombre de la Wi-Fi y nombre dado al adaptador |
| DNS | Resultado y duración de los nombres de prueba | Historial o caché de consultas |
| Equipo | Versión de Windows e identificadores aleatorios | Nombre del equipo, dominio y número de serie |
| Errores | Código propio de KERASS | Mensaje original, que puede incluir rutas con el nombre del usuario |
| Eventos (versión futura) | Registro, origen, identificador, nivel, hora y repeticiones | Mensaje, datos del evento y usuario asociado |

Dos aclaraciones:

- El servidor verá la **IP de origen** de la conexión, aunque el informe no la incluya. Se limitaría a los registros técnicos, con retención corta.
- Los datos técnicos de un equipo asignado a una persona **pueden seguir siendo datos personales**. En una organización real habría que informar a los usuarios y revisar la normativa aplicable.

## 8. Errores, reintentos y recuperación

Principio general: **ante un fallo, el agente envía menos información o espera; nunca reduce la seguridad**. Por ejemplo, si el certificado del servidor no es válido, no envía nada.

Está implementado lo que afecta al funcionamiento local: tiempo límite por comprobación, códigos de error, escritura segura, bloqueo de ejecuciones simultáneas y protección de la identidad. También, el alta y la credencial protegida (bloque 4D), y la cola, el envío y las esperas tras un fallo (entrega 9, [D-50](DECISIONS.md#d-50-cola-y-envío-de-informes)). La ronda automática añade el límite global de tiempo, la limpieza de informes antiguos y un registro local (bloque 10B, [D-55](DECISIONS.md#d-55-estado-mantenimiento-programado-y-agente-desatendido)). **La configuración remota es diseño futuro.** El [comportamiento exacto](../AGENTE-POWERSHELL.md#qué-ocurre-con-cada-respuesta) está en la guía.

### Respuesta ante cada problema

| Situación | Comportamiento |
|---|---|
| Sin red, error 5xx o certificado no válido | Conserva el informe y reintenta con espera progresiva |
| Servidor saturado (429 o 503) | Respeta la espera indicada por el servidor, con un máximo de 1 hora |
| Envío demasiado lento (408) | Conserva el informe y reintenta con espera progresiva |
| Credencial rechazada (401 o 403) | Conserva los informes, reintenta con la espera máxima y avisa en el registro local |
| Informe rechazado (400, 409, 413 o 422) | Lo aparta: repetirlo daría el mismo error y bloquearía la cola |
| Comprobación bloqueada | La corta y la marca como `timeout` |
| Comprobación con fallo | Marca `error` con un código; las demás continúan |
| Reloj incorrecto | Envía igualmente; el servidor registra la desviación |

### Reintentos

Un reintento progresivo espera cada vez más. Así no se satura un servidor que intenta recuperarse.

| Fallo consecutivo | Espera recomendada |
|---|---|
| 1 | 5 minutos |
| 2 | 10 minutos |
| 3 | 20 minutos |
| 4 o más | 30 minutos |

- A cada espera se le suma una **variación aleatoria** de hasta un minuto. Sin ella, todos los equipos volverían a la vez tras una caída.
- El mínimo es de 5 minutos porque la tarea programada se ejecuta con esa frecuencia. Entre rondas el proceso no existe, por lo que la hora del próximo intento se guarda en disco.
- Mientras tanto **se siguen recopilando informes**.
- Al recuperar la conexión, se envía primero el informe más reciente, para conocer el estado actual, y después los pendientes en grupos pequeños.
- Un reintento envía **exactamente el mismo archivo**, con el mismo `report_id`. Eso permite al servidor [reconocer duplicados](OVERVIEW.md#protección-frente-a-duplicados).
- La cola se limita a 24 horas o 50 MB. Al llenarse se descartan los informes más antiguos y se informa de cuántos se perdieron.

### Recuperación

| Fallo | Protección |
|---|---|
| Corte de luz al escribir | Se escribe en un archivo temporal y después se renombra; nunca queda un informe a medias con nombre válido |
| Archivo de la cola dañado | Se aparta y se continúa con el siguiente |
| Dos ejecuciones a la vez | Un bloqueo permite una sola |
| Ronda que no termina | Límite de tiempo global y nueva ejecución en el siguiente turno |
| Configuración remota no válida | Se rechaza entera y se conserva la última válida |
| Identidad o credencial perdida o dañada | El agente **no crea otra por su cuenta**: deja de enviar y pide una nueva alta |
| Disco lleno | No amplía la cola, intenta enviar lo pendiente y lo registra |

El registro local de la ronda tiene tamaño limitado y códigos de error, sin credenciales ni datos excluidos por privacidad. El agente informa también de su propia salud: duración de la ronda, informes en cola y descartados.

En PowerShell, cortar una operación bloqueada no siempre es sencillo. El agente la abandona y fuerza el cierre del proceso si se inició con `-File`. Las pruebas automáticas lo comprueban en PowerShell 5.1 y 7.6.6, con un bloqueo simulado.

## 9. Ejecutor de acciones (fase 4)

El agente está en contacto con la red y el ejecutor tiene privilegios. Mantenerlos separados evita que un fallo en el primero otorgue directamente el control del equipo.

El ejecutor:

- No tiene conexión de red y recibe órdenes por un canal local con acceso restringido.
- **Verifica por sí mismo** firma, equipo de destino, acción, parámetros, caducidad, aprobación y uso único.
- Solo conoce las acciones incluidas en su versión instalada.
- No acepta scripts, comandos ni rutas arbitrarias.
- Anota la orden como usada **antes** de ejecutarla. Si el equipo se apaga a mitad, el resultado será «desconocido» y no se repetirá.
- Registra cada petición, incluidas las rechazadas, en el Visor de eventos.

El diseño detallado se haría y revisaría antes de la fase 4. Las garantías se describen en [SECURITY.md](SECURITY.md#7-órdenes-de-reparación-fase-4).

## 10. Cierre de la fase 1

**La fase 1 está cerrada documentalmente** desde el 23 de diciembre de 2026 (D-30). Dejó pendiente la validación en Windows 11 y PowerShell 7; la tabla indica su situación actual, con los [resultados del laboratorio](../AGENTE-POWERSHELL.md#validación-en-el-laboratorio-fase-2).

| Criterio | Estado |
|---|---|
| Informe conforme al contrato, sin permisos de administrador | Cumplido |
| Cubre CPU, RAM, disco, servicios, conectividad y DNS, y nada más | Cumplido |
| Distingue «no permitido», «no compatible», «tiempo agotado», «error» y «correcto» | Cumplido |
| Una comprobación fallida no impide las demás | Cumplido |
| Una prueba confirma que no hay datos excluidos por privacidad | Cumplido en el equipo de desarrollo |
| Solo escribe en su propia carpeta de datos | Cumplido |
| Pruebas en PowerShell 5.1 | Cumplido: 79 de 79, en Windows 10 con la versión 5.1.19041.6456 (Desktop) |
| Pruebas en PowerShell 7, con el mismo formato de informe | Cumplido en la fase 2: 124 correctas, 1 omitida y 0 fallidas en la 7.6.6, con el mismo contrato |
| Comprobación en Windows 11 | **Aplazada** por requisitos de hardware (D-32) |
| Decisión sobre las diferencias con el diseño | Cumplido |
| Revisión y aprobación final | Cumplido |
