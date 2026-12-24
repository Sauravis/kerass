# Servicio central

Primera pieza del servicio central de KERASS, correspondiente a la [entrega 1](architecture/PHASE-3.md#entrega-1-esqueleto-que-arranca) de la fase 3A. **Solo responde si está en marcha.** No recibe informes, no usa base de datos, no identifica agentes y no se comunica con LEVIAIR.

Es un entorno de desarrollo local, no una instalación de producción.

## Qué hace falta

Docker Desktop. No hay que instalar .NET en Windows: se compila dentro de un contenedor.

> Si hay otros proyectos configurados para arrancar con Docker, como LEVIAIR, se encenderán al abrirlo. KERASS no arranca solo.

## Cómo ejecutarlo

Desde la carpeta del repositorio, en PowerShell:

```powershell
# Ejecutar las pruebas
docker compose -f deploy/compose.yaml run --rm --build tests

# Arrancar el servicio
docker compose -f deploy/compose.yaml up -d --build api

# Comprobar que responde
curl.exe -i http://127.0.0.1:5080/health/live

# Ver sus registros
docker compose -f deploy/compose.yaml logs api

# Detenerlo y retirar sus contenedores y su red
docker compose -f deploy/compose.yaml --profile test down
```

| Parte del comando | Significado |
|---|---|
| `-f deploy/compose.yaml` | Archivo que describe los contenedores |
| `run --rm` | Ejecuta una tarea y borra su contenedor al terminar |
| `up -d` | Arranca el servicio en segundo plano |
| `--build` | Vuelve a crear la imagen si el código ha cambiado |
| `--profile test` | Incluye también el contenedor de pruebas |

La primera vez se descargan las imágenes y los paquetes. Las pruebas terminan con el código `0` si todo va bien y con otro distinto si algo falla.

## Qué responde

| Petición | Respuesta | Por qué |
|---|---|---|
| `GET /health/live` | 200, `Healthy` | El programa está en marcha |
| Una ruta que no existe | 404 | No se da por buena cualquier dirección |
| `POST /health/live` | 405 | La ruta solo admite consultas `GET` |
| Una cabecera `Host` distinta de `localhost` o `127.0.0.1` | 400 | Lista `AllowedHosts` |

**`/health/ready` no existe todavía.** Indicará si el servicio puede trabajar, base de datos incluida. Llegará con PostgreSQL en la entrega 3; ahora diría lo mismo que `live`.

## Cómo está organizado

```mermaid
flowchart LR
    W["Windows<br/>127.0.0.1:5080"] --> A["Contenedor api<br/>puerto 8080"]
    T["Contenedor tests<br/>sin red"] -.->|"API en memoria"| C["Kerass.Api"]
    A --> C
```

| Archivo | Función |
|---|---|
| `server/Kerass.Server.slnx` | La *solución*: agrupa los proyectos |
| `server/global.json` | Fija la versión del SDK de .NET |
| `server/Directory.Build.props` | Ajustes comunes; los avisos del compilador cuentan como errores |
| `server/src/Kerass.Api/Program.cs` | Punto de entrada: prepara la aplicación y define la ruta |
| `server/src/Kerass.Api/appsettings.json` | Configuración: nombres admitidos y detalle de los registros |
| `server/tests/Kerass.IntegrationTests/` | Pruebas automáticas |
| `server/Dockerfile` | Cómo se crean las imágenes |
| `server/.dockerignore` | Qué no se copia a ellas |
| `deploy/compose.yaml` | Cómo se ejecutan los contenedores |

`Program.cs` tiene las dos partes de cualquier aplicación ASP.NET Core: primero se registran los **servicios** que necesita y después se definen las **rutas** que atiende.

**Separación prevista:** `Kerass.Api` se ocupa de HTTP. Las reglas irán en otro proyecto, `Kerass.Core`, que se creará en la entrega 2, cuando exista la primera. Así las reglas no dependerán de la web.

### El Dockerfile, por etapas

1. **build:** compila con el SDK.
2. **test:** ejecuta las pruebas.
3. **publish:** separa los archivos que necesita la API.
4. **final:** parte de una imagen con solo lo necesario para ejecutar y copia esos archivos. No contiene compilador, código fuente ni pruebas.

### Versiones y dependencias

| Qué se fija | Dónde |
|---|---|
| SDK de .NET, 10.0.405 | `global.json`, y la imagen en el `Dockerfile` |
| Imágenes de Docker | `Dockerfile`, con su huella `sha256` |
| Paquetes de las pruebas: `xunit.v3` 4.0.4 y `Microsoft.AspNetCore.Mvc.Testing` 10.0.16 | `Kerass.IntegrationTests.csproj`, con versión exacta |
| Ejecutor de pruebas | Lo incorpora `xunit.v3`: el proyecto de pruebas es un programa que se ejecuta directamente |

`global.json` **solo fija el SDK**; no elige el ejecutor de pruebas. Por eso no se usa el comando `dotnet test`, que no se ha probado con esta configuración.

La API no usa paquetes externos. Los paquetes que necesitan a su vez los de pruebas no tienen un archivo de bloqueo propio; se podrá añadir si crece su número.

## Seguridad del contenedor

| Medida | Efecto |
|---|---|
| Puerto publicado solo en `127.0.0.1` | No se puede acceder desde otros equipos |
| Usuario sin privilegios | El programa no se ejecuta como administrador |
| Sistema de archivos de solo lectura, salvo `/tmp` | No puede modificarse a sí mismo |
| Sin permisos especiales de Linux ni posibilidad de obtenerlos | Limita el daño si hubiera un fallo |
| 256 MB de memoria como máximo | No puede agotar el equipo |
| Sin arranque automático | Solo funciona cuando se pide |
| Telemetría de las herramientas de .NET desactivada | No envían datos de uso |

Todavía **no hay HTTPS** ni autenticación. Es aceptable porque solo responde a este equipo y no maneja datos. La ruta de salud se reservará a la red interna cuando exista el proxy, en la entrega 7.

## Resultados

Obtenidos el 24 de diciembre de 2026 en el equipo de desarrollo, con Windows 10 Pro 22H2 y Docker Engine 29.10.2.

| Comprobación | Resultado |
|---|---|
| Compilación | 0 errores y 0 avisos |
| Pruebas automáticas | 3 de 3 correctas |
| Errores introducidos a propósito en copias temporales | 3 de 3 detectados: cambiar la ruta, admitir `POST` y responder bien a cualquier dirección |
| Peticiones reales desde Windows | 200, 404 y 405, como se esperaba |
| Acceso | El puerto solo escucha en `127.0.0.1` |
| Usuario y permisos | Usuario 1654, sin permisos especiales |
| Escritura en la carpeta del programa y en `/etc` | Rechazada; `/tmp` sí admite escritura |
| Imagen final | Sin SDK ni código fuente |
| Cierre | Ordenado, en menos de un segundo y con código 0 |

| Recurso | Medición |
|---|---|
| Memoria de la API en reposo | 21,5 MB |
| Tras 300 peticiones seguidas | 24,8 MB |
| Máximo del contenedor en esa prueba | 32 MB |
| RAM libre mínima del equipo al compilar y probar | 4,2 GB, con LEVIAIR encendido |
| Espacio ocupado en el disco C: | Unos 0,4 GB, algo más de los 0,3 previstos |

## Limitaciones

- Las 300 peticiones, una tras otra, sirven para medir memoria. **No son una prueba de carga.**
- No se ha intentado acceder desde otro equipo; se ha comprobado en qué dirección escucha el puerto.
- No se ha medido por separado la memoria de la compilación, solo la RAM libre del equipo.
- Solo se ha probado en este equipo.
- No hay comprobación de salud automática de Docker (`healthcheck`). Se valorará en la entrega 3.
