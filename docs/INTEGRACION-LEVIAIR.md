# Conexión con LEVIAIR

> **Entrega 1 de 5 del bloque 3B.3** ([D-48](architecture/DECISIONS.md#d-48-conexión-con-el-leviair-real)), implementada y probada el 24 de diciembre de 2026 **solo contra la [copia aislada](PRUEBA-LEVIAIR.md)**. No está activada: KERASS real sigue detenido, sin estas migraciones y sin conexión con el LEVIAIR real. Los pasos que tocan los entornos reales necesitan una autorización para cada entrega.

## Cómo se conectan

```mermaid
flowchart LR
    A["API de KERASS"] -->|"HTTPS<br/>red itsm"| P["itsm-proxy"]
    P -->|"HTTP<br/>red de enlace"| N["nginx de LEVIAIR"]
    N -->|"red de LEVIAIR"| H["PHP"] --> M[("MySQL")]
```

- **`itsm-proxy`** es un nginx pequeño, propio de KERASS. Pone el HTTPS que LEVIAIR no tiene en desarrollo y solo deja pasar cinco operaciones.
- **La red de enlace** une solo ese proxy y el nginx de LEVIAIR. PHP y MySQL no están en ella, así que el proxy no puede alcanzarlos.
- Las redes `itsm` y de enlace son internas: sin salida a Internet y sin puertos en Windows.

Entre el proxy y LEVIAIR viaja HTTP sin cifrar, también la contraseña. No sale de esa red interna del equipo; no valdría entre dos máquinas.

## Qué impide un envío no deseado

1. **`compose.yaml` no sabe nada de LEVIAIR.** Con el Compose habitual no hay cuenta, proxy ni red. Hay que añadir `compose.itsm.yaml` expresamente, y se niega a arrancar sin la cuenta.
2. **Cada arranque empieza en pausa.** La API lo anota en la base antes de enviar nada. Si la base no responde, no envía y lo intenta de nuevo.
3. **Solo una persona puede reanudar.** Lo exige la propia base de datos: la cuenta de la API puede poner la pausa, pero no quitarla.
4. **Lo acumulado no sale solo.** Al reanudar se envía lo que llegue desde ese momento. Lo anterior queda **retenido** hasta revisarlo uno a uno.
5. **Dos tickets por hora**, o entre 1 y 20 si se configura.

> Como cada arranque pausa, tras reiniciar el equipo o la API hay que reanudar a mano. Es deliberado.

## Uso diario

`$c` evita repetir los dos archivos. `<org>` es el identificador de la organización.

```powershell
$c = 'compose', '-f', 'deploy/compose.yaml', '-f', 'deploy/compose.itsm.yaml'

docker @c run --rm itsm-check                                          # Conexión, cuenta y categoría. No crea nada
docker @c run --rm admin itsm status --organization <org>              # Activo o en pausa, y cuántos hay
docker @c run --rm admin itsm pause --organization <org>               # Detener el envío
docker @c run --rm admin itsm resume --organization <org>              # Reanudar para lo nuevo

docker @c run --rm admin ticket list --organization <org>              # Los retenidos aparecen como "retenido"
docker @c run --rm admin ticket show --organization <org> --ticket <id>      # Leer lo que se enviaría
docker @c run --rm admin ticket release --organization <org> --ticket <id>   # Autorizarlo
```

- Para **descartar** un retenido, se cierra su incidencia con `incident close`. Si ya se había intentado, no se cancela: basta con no autorizarlo.
- Autorizar no reanuda: con el envío en pausa, el encargo espera.
- Una autorización no caduca. Si llega otra pausa antes de que salga, se enviará al reanudar.
- Pausar no corta un envío que ya esté en marcha: termina en menos de un minuto y su resultado se anota.
- Un envío interrumpido aparece como «enviándose» hasta que caduca su reserva (2 minutos y 45 segundos) y, con el envío reanudado, pasa a «retenido». Al autorizarlo, KERASS busca antes si el ticket ya existe.
- Pausar, reanudar y autorizar quedan en la auditoría. La pausa automática del arranque queda en `itsm status` y en los registros de la API, no en la auditoría.

`itsm-check` termina con 0 si todo va bien, 1 si LEVIAIR rechaza la cuenta o falta la categoría, 2 si la configuración es incorrecta y 3 si no hay conexión. **Con la cuenta rechazada no conviene repetirlo:** LEVIAIR la bloquea 15 minutos al quinto fallo.

## Instalación

> **Sin autorizar.** Es el procedimiento previsto para las entregas 2 a 4, probado con la copia.

1. **Actualizar KERASS** (entrega 2): copia de seguridad comprobada, migraciones `0003` a `0005` e imágenes nuevas. Sin integración.
2. **Preparar LEVIAIR** (entrega 3): una cuenta con rol `user` y la categoría «Monitorización». Las crea su administrador.
3. **Guardar la cuenta.** Pide la contraseña sin mostrarla y la escribe en `deploy/.env`, que solo pueden leer el usuario actual, los administradores y el sistema:

   ```powershell
   .\deploy\Set-KerassItsm.ps1 -OrganizationId <org> -Email <correo> -CategoryId <número>
   ```

4. **Arrancar en pausa** y crear la red de enlace: `docker @c up -d`
5. **Conectar el nginx de LEVIAIR** a esa red. Es lo único que cambia en LEVIAIR, y no modifica sus archivos:

   ```powershell
   docker network connect --alias leviair-web kerass-leviair-enlace leviair-nginx-1
   ```

6. **Comprobar** con `itsm-check`. El envío sigue en pausa.
7. **Reanudar** (entrega 4), con un único ticket ficticio.

### Configuración

| Dato en `deploy/.env` | Contenido |
|---|---|
| `KERASS_ITSM_ORGANIZATION_ID` | Organización de KERASS que crea tickets |
| `KERASS_ITSM_EMAIL` y `KERASS_ITSM_PASSWORD` | Cuenta técnica. La contraseña no admite comillas simples ni barras invertidas |
| `KERASS_ITSM_CATEGORY_ID` | Número de la categoría |
| `KERASS_ITSM_MAX_PER_HOUR` | De 1 a 20; 2 si no se indica |

`Set-KerassItsm.ps1 -MaxPerHour <n>` cambia el límite, y con `-Remove` retira todos estos datos. Los cambios se aplican al recrear la API con `docker @c up -d`.

## Seguridad

| Medida | Detalle |
|---|---|
| Rutas permitidas | Iniciar sesión, consultarla, buscar una referencia, leer el catálogo y crear un ticket. Se comparan tal como llegan; lo demás recibe 404 sin llegar a LEVIAIR |
| Destino fijo | Solo `leviair-web`. No es un proxy genérico |
| Cabeceras | Solo pasan la sesión, el token CSRF y el tipo de contenido |
| Tamaño | 16 KiB como máximo por petición |
| Certificado | Solo para el nombre `itsm-proxy`, durante un año. Solo confían en él la API y `itsm-check`; no se instala en Windows |
| Clave privada | En un volumen que solo montan el proxy y quien la crea. Solo la lee la cuenta de nginx |
| Contenedor | Sin root, sin privilegios, disco de solo lectura y 64 MiB |
| Registros | Operación y código HTTP. Nada de direcciones, contenido ni cuentas |

**Lo que no cubre:** quien administre Docker en este equipo puede leer la contraseña en la configuración del contenedor. LEVIAIR, además, anota en sus registros la referencia de cada búsqueda.

## Recuperación

| Situación | Qué hacer |
|---|---|
| Hay que detenerlo todo ya | `itsm pause`. Si no responde, `docker stop kerass-itsm-proxy-1`: sin proxy no sale nada |
| Volver a KERASS sin LEVIAIR | `docker compose -f deploy/compose.yaml up -d` recrea la API sin la conexión. El proxy queda suelto: `docker stop kerass-itsm-proxy-1` |
| LEVIAIR «no ha respondido como se esperaba» | Está apagado, o se ha recreado su nginx y ha perdido el enlace: repetir el paso 5. Reiniciarlo no lo pierde |
| Separar los dos sistemas | `docker network disconnect kerass-leviair-enlace leviair-nginx-1` |
| `docker compose down` no puede quitar la red | El nginx de LEVIAIR sigue conectado. Usar `stop`, o separarlos antes |
| Cuenta rechazada | El envío se pausa al primer fallo. Corregirla con `Set-KerassItsm.ps1`, recrear la API, `itsm-check` y reanudar |
| Certificado caducado | Se renueva solo al ejecutar `docker @c up -d`, pero solo si **ya** ha caducado. Para adelantarlo: `docker @c run --rm itsm-certificate renew`. Después, en ambos casos: `docker @c restart itsm-proxy api` |
| Tickets duplicados | `ticket list` los señala. KERASS no los borra ni los cierra |

## Resultados

Del 24 de diciembre de 2026, con datos ficticios y sin tocar los entornos reales.

| Comprobación | Resultado |
|---|---|
| Pruebas de siempre | 667 correctas de 667, sin omisiones |
| Pruebas nuevas: pausa, retención, límite, permisos y comprobación | 26 correctas de 26 |
| Integración con la copia de LEVIAIR | 69 correctas de 69 |
| Despliegue real contra la copia (`itsm-test.sh`) | 71 comprobaciones correctas |
| Recorrido con muertes y reinicios de 3B.2, adaptado a la pausa | Correcto: 6 encargos, 6 tickets y 0 duplicados |
| Defectos introducidos a propósito | 7 detectados de 7 |

`itsm-test.sh` usa los mismos `compose.yaml` y `compose.itsm.yaml` en un proyecto de Docker aparte, sin el puerto y con las imágenes de la prueba. Comprueba, entre otras cosas:

- **Aislamiento.** El proxy alcanza nginx por nombre y por IP, y no alcanza MySQL, PHP, Internet ni la base de KERASS. MySQL y PHP sí respondían en ese momento desde su propia red.
- **Rutas.** Las cinco permitidas llegan a LEVIAIR; 24 variantes, no.
- **TLS.** Se rechazan un certificado desconocido, otro nombre y TLS 1.1.
- **Reinicios.** Con el envío activo, cupo libre y dos encargos autorizados, se mata la API, se arranca sin base de datos, se recrea, se para todo y se vuelve al Compose habitual. En ningún caso sale una sola petición. Al reanudar, los dos salen una vez.

```bash
bash deploy/leviair-copy/build.sh       # Compilar, sin red
bash deploy/leviair-copy/start.sh       # Arrancar la copia
bash deploy/leviair-copy/itsm-test.sh   # Unos cuatro minutos; sin otras pruebas a la vez
```

Dos cambios respecto a 3B.1: el límite pasa de 20 a 2 tickets por hora, y al reanudar tras una cuenta rechazada los encargos anteriores ya no salen solos. Cuatro pruebas antiguas se adaptaron a ese comportamiento.

## Limitaciones

- No se ha probado con la instalación real de LEVIAIR.
- Con muchos encargos retenidos, autorizarlos uno a uno es lento. No hay una orden para todos, a propósito.
- El proxy depende de que LEVIAIR conserve esas cinco rutas. Si cambian, responderá 404 y el envío fallará, sin crear nada.
- Nada avisa de que el certificado va a caducar.
- Los tickets llegan como **P3 (media)**, aunque el problema sea crítico.
