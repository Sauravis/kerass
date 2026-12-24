# Prueba con una copia de LEVIAIR

> Bloque 3B.2, probado y cerrado el 24 de diciembre de 2026 ([D-47](architecture/DECISIONS.md#d-47-prueba-con-una-copia-aislada-de-leviair)). **KERASS no se ha conectado al LEVIAIR real.** Esa conexión es el bloque [3B.3](INTEGRACION-LEVIAIR.md): solo está preparada su entrega 1, también contra esta copia.
>
> Los resultados son los de aquel día. Después, el límite por hora y las pausas cambiaron (D-48), y las pruebas y el recorrido se adaptaron.

En 3B.1 los tickets se enviaban a un simulador escrito por nosotros. Aquí se usa el **código real de LEVIAIR** (commit `b842aa6`) con su propia base MySQL, en una copia aislada y con datos ficticios.

## Cómo está montada

```mermaid
flowchart LR
    subgraph K["Red de KERASS de pruebas, sin salida"]
        T["Pruebas"] --> A["API"]
        A --> P1[("PostgreSQL<br/>en memoria")]
    end
    subgraph L["Red de la copia de LEVIAIR, sin salida"]
        N["nginx"] --> H["PHP"] --> M[("MySQL<br/>volumen propio")]
    end
    A -->|HTTPS| X["Intermediario"]
    T -->|HTTPS| X
    X -->|HTTP| N
```

**El intermediario** es la única pieza conectada a las dos redes. Existe solo para las pruebas y hace tres cosas:

- **Pone el HTTPS.** LEVIAIR, en modo desarrollo, solo atiende HTTP, y KERASS se niega a enviar una contraseña sin cifrar.
- **Limita lo que pasa.** El destino está escrito en el código y solo reenvía cuatro peticiones: iniciar sesión, consultarla, buscar tickets y crearlos. Lo demás recibe un 404 sin llegar a LEVIAIR.
- **Provoca fallos** cuando una prueba lo pide: cortes, respuestas lentas o perdidas y errores HTTP. Las órdenes llegan por otro puerto y con una clave.

## Cómo ejecutarla

Con Git Bash, desde la raíz del repositorio. Necesita Node.js, OpenSSL y las imágenes ya presentes en el equipo, incluida `kerass-tests:dev`. **No descarga nada:** si falta algo, falla.

```bash
bash deploy/leviair-copy/prepare.sh ../leviair   # Una vez: código, claves y certificados
bash deploy/leviair-copy/build.sh                # Compilar, sin red
bash deploy/leviair-copy/start.sh                # Arrancar la copia y comprobar el aislamiento
bash deploy/leviair-copy/run-tests.sh            # Pruebas: unos 3 minutos
bash deploy/leviair-copy/walkthrough.sh          # Recorrido con reinicios: unos 6 minutos
bash deploy/leviair-copy/inspect.sh              # Comparar las dos bases de datos
bash deploy/leviair-copy/itsm-test.sh            # Despliegue de 3B.3: unos 4 minutos, sin otras pruebas a la vez
docker compose -p kerass-leviair-copia stop      # Detener, sin borrar nada
```

- El recorrido exige una base de KERASS vacía. Si ya hubo uno, el script indica cómo vaciarla.
- Cada tanda gasta 6 intentos de sesión fallidos. LEVIAIR bloquea la dirección al llegar a 20 en 15 minutos: no conviene repetirla más de tres veces seguidas.
- El código, las claves y los certificados están en `%LOCALAPPDATA%\KERASS-leviair-copia`, fuera del repositorio.

## Aislamiento

| Medida | Cómo se comprueba |
|---|---|
| Ningún puerto publicado en Windows | `check-isolation.sh`, con lo que dice Docker |
| Redes propias y sin salida a Internet | Igual; además, intentos de conexión fallidos |
| Solo el intermediario está en las dos redes | Igual |
| Volúmenes propios; ninguna carpeta de LEVIAIR ni de KERASS reales | Igual |
| KERASS no alcanza nginx, PHP ni MySQL | Por nombre y por dirección IP |
| Certificados solo para los contenedores de prueba | No se instalan en Windows. KERASS rechaza uno desconocido o con otro nombre |

Del LEVIAIR real solo se **lee** su carpeta: el código sale de `git archive`, que no incluye `.env`, adjuntos ni datos, y se copian las librerías de `vendor`, que coinciden con `composer.lock`. Las cuentas y categorías las crean las propias migraciones y órdenes de LEVIAIR.

## Resultados

Del 24 de diciembre de 2026, solo con datos ficticios.

| Comprobación | Resultado |
|---|---|
| Pruebas de integración con la copia | 69 correctas de 69, sin omisiones. Varias se repiten contra el simulador, y los dos se comportan igual |
| Pruebas de siempre | 667 correctas de 667, sin omisiones: 294 unitarias y 373 de integración |
| Defectos introducidos a propósito | 10 detectados de 10 |
| Base MySQL de la copia | 129 tickets con 129 referencias distintas; ningún comentario, adjunto ni cambio |

### Qué hace KERASS ante cada fallo

| Situación | Origen | Resultado |
|---|---|---|
| 401, contraseña incorrecta | LEVIAIR | Un solo intento y pausa hasta reanudar a mano |
| 401, sesión caducada a los 60 segundos | LEVIAIR | Abre otra y crea el ticket en el mismo intento |
| 403, token CSRF inválido | LEVIAIR | Pide otro y repite una vez |
| 403, sin permiso | Provocado | Queda fallido, sin repetirse solo |
| 422, categoría inexistente | LEVIAIR | Queda fallido, sin repetirse solo |
| 429, tras cinco contraseñas incorrectas | LEVIAIR | Espera los casi 15 minutos que pide |
| 500, con MySQL apagado | LEVIAIR | Espera, busca y crea |
| 500, 502, 503 y 504 | Provocado | Espera, busca y crea |
| Ticket creado y respuesta perdida, ilegible, con error o de más de 15 segundos | Provocado | Lo encuentra y no crea otro |

El 403 por permisos es provocado porque todos los roles de LEVIAIR pueden crear tickets.

### Recorrido con procesos reales

| Paso | Resultado |
|---|---|
| Un informe con dos problemas críticos, enviado tres veces | Dos tickets |
| Un informe solo con advertencias | Ningún ticket |
| Matar la API con el ticket creado y sin respuesta, y reiniciar LEVIAIR entero | Recuperado en 152 segundos, sin duplicados |
| Apagar MySQL durante un envío | LEVIAIR responde 500; recuperado en 110 segundos tras volver, sin duplicados |
| Resolver el problema | KERASS cierra su incidencia y no envía nada; los tickets siguen iguales |
| Claves, referencias o identificadores en los registros de KERASS | Ninguno |
| Al terminar | **6 encargos, 6 tickets y 0 duplicados** |

Un ticket real de la copia:

```text
[KERASS-RFMCKCVCSTJG] Crítico: queda muy poco espacio en C: en Puesto ficticio 1

KERASS ha detectado un problema en un equipo.

Problema: queda muy poco espacio en C:
Gravedad: crítica
Equipo: Puesto ficticio 1
Detectado: 24/12/2026 18:30 UTC
Referencia: KERASS-RFMCKCVCSTJG

Ticket creado automáticamente. KERASS no lo actualiza ni lo cierra.
```

El código que envía los tickets no necesitó ningún cambio. En KERASS solo se añadió un permiso para que las pruebas nuevas usen una clase interna.

**Recursos:** los contenedores de la prueba ocuparon unos 400 MiB en reposo y 730 como máximo medido con las pruebas en marcha. La RAM libre del equipo no bajó de 4,2 GiB en las mediciones; no se midió durante la compilación. En disco, 1 GB.

## Limitaciones

- **La prioridad no refleja la gravedad.** LEVIAIR crea los tickets como **P3 (media)**, aunque el problema sea crítico: una cuenta con rol `user` no puede elegir impacto ni urgencia. Se acepta de forma provisional. La gravedad sí aparece en el título y en la descripción.
- **Todos los tickets van a una sola categoría.**
- Se ha probado el código de un commit en modo desarrollo, **no la instalación real**. Si LEVIAIR cambia, hay que repetir la prueba.
- **LEVIAIR anota las referencias.** Sus registros de nginx y PHP guardan la dirección de cada búsqueda, que incluye la referencia del ticket. No es un dato secreto ni personal.
- No se ha probado el worker de LEVIAIR ni el correo: sus avisos se quedan en la cola de la copia.
- No es una prueba de carga.
- **La conexión con el LEVIAIR real** se describe en [su guía](INTEGRACION-LEVIAIR.md).
