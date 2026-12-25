#!/bin/bash
# Prueba deploy/compose.yaml y deploy/compose.itsm.yaml, los archivos de verdad, en un proyecto aparte y contra la copia de LEVIAIR.
# Necesita la copia en marcha (start.sh) y sin otras pruebas a la vez, porque cuenta sus tickets. Dura unos tres minutos: comprobar que algo no se envía exige esperar.
. "$(dirname "$0")/common.sh"
enough_memory
test_project=kerass-itsm-prueba link=kerass-itsm-prueba-enlace folder="$copy/itsm" org=aaaaaaaa-0000-4000-8000-000000000001
nginx=$project-nginx-1 proxy=$test_project-itsm-proxy-1 api=$test_project-api-1 probe=$test_project-probe-1
mkdir -p "$folder/data"
export ITSM_TEST_DIR="$folder"
if [ ! -f "$folder/.env" ]; then
  ( umask 077
    for name in SUPERUSER OWNER API ADMIN; do echo "KERASS_DB_${name}_PASSWORD=$(openssl rand -hex 24)"; done > "$folder/.env"
    printf '%s\n' "KERASS_ITSM_ORGANIZATION_ID=$org" "KERASS_ITSM_EMAIL='kerass@leviair-copia.example'" "KERASS_ITSM_PASSWORD='$(secret KERASS_PASSWORD)'" KERASS_ITSM_CATEGORY_ID=3 "KERASS_ITSM_LINK_NETWORK=$link" >> "$folder/.env" )
fi
[ -f "$folder/trusted.pem" ] || : > "$folder/trusted.pem"
# "-p" manda sobre el nombre escrito en compose.yaml. Sin él, esto tocaría el KERASS real: se comprueba antes de hacer nada.
usual() { docker compose -p $test_project --env-file "$folder/.env" -f deploy/compose.yaml -f "$folder/usual.yaml" "$@"; }
full() { docker compose -p $test_project --env-file "$folder/.env" -f deploy/compose.yaml -f deploy/compose.itsm.yaml -f $here/compose.itsm-test.yaml "$@"; }
printf 'services:\n  api: {image: "kerass-api:3b3-prueba", build: !reset null, pull_policy: never, ports: !reset [], restart: "no"}\n  db: {restart: "no"}\n  certificate: {build: !reset null, pull_policy: never}\n  admin: {image: "kerass-admin:3b3-prueba", build: !reset null, pull_policy: never}\n' > "$folder/usual.yaml"
for kind in usual full; do
  $kind config --format json | LINK=$link node -e '
    const c = JSON.parse(require("fs").readFileSync(0)), ours = name => name.startsWith("kerass-itsm-prueba");
    const names = [c.name, ...Object.values(c.networks).map(n => n.name), ...Object.values(c.volumes).map(v => v.name)];
    if (!names.every(ours) || Object.values(c.services).some(s => s.ports?.length)) { console.error("El proyecto de prueba no está separado del real."); process.exit(1); }'
done

fail() { echo "FALLO: $1"; exit 1; }
count=0
same() { [ "$1" = "$2" ] || fail "$3: $1, y se esperaba $2"; count=$((count + 1)); echo "  $3: correcto"; }
until_() { local start=$SECONDS; while [ "$($2 || true)" != "$3" ]; do [ $((SECONDS - start)) -lt "$1" ] || fail "$4: $($2)"; sleep 1; done; count=$((count + 1)); echo "  $4: correcto a los $((SECONDS - start)) s"; }
agent() { docker exec $probe bash /walkthrough/agent.sh "$@"; }
admin() { full run --rm --no-deps -T admin "$@" --organization $org 2> /dev/null; }
sql() { docker exec -i $test_project-db-1 psql -U postgres -d kerass -At -v ON_ERROR_STOP=1; }
queue() { echo "SELECT coalesce(string_agg(state || ' ' || n, ', ' ORDER BY state), 'ninguno') FROM (SELECT state, count(*) n FROM tickets GROUP BY state) x" | sql; }
reason() { echo "SELECT coalesce(pause_reason, 'activo') FROM itsm_status" | sql; }
tickets() { echo 'SELECT count(*) FROM tickets' | mysql_; }
seen() { docker logs $proxy 2>&1 | grep -c "itsm-proxy $1" || true; }
ip() { docker inspect -f "{{with index .NetworkSettings.Networks \"$2\"}}{{.IPAddress}}{{end}}" "$1"; }
# Parejas de destino y puerto, todas a la vez.
from_proxy() { docker exec $proxy sh -c 'n=0; while [ $# -gt 0 ]; do n=$((n + 1)); (nc -z -w 3 "$1" "$2" 2> /dev/null && echo sí || echo no) > /tmp/reach$n & shift 2; done; wait; i=1; while [ $i -le $n ]; do cat /tmp/reach$i; i=$((i + 1)); done' sh "$@" | xargs; }
ready() { agent ready; }
# Método, ruta y opciones de curl. Devuelve el código HTTP.
ask() { local method=$1 path=$2; shift 2; docker exec $probe curl -s --max-time 20 --path-as-is --cacert /itsm-certificate/itsm-proxy.pem -o /dev/null -w '%{http_code}' -X "$method" "$@" "https://itsm-proxy:8443$path" || true; }

echo "1. El Compose habitual no puede enviar tickets"
same "$(docker compose -p $test_project --env-file "$folder/.env" -f deploy/compose.yaml --profile admin --profile test config --no-interpolate | sed "s/$test_project//" | grep -ciE 'itsm|leviair|enlace' || true)" 0 "sin plataforma, proxy ni red de enlace"
missing=$(docker compose -p $test_project --env-file deploy/.env.example -f deploy/compose.yaml -f deploy/compose.itsm.yaml config 2>&1 > /dev/null && echo arranca || true)
same "$(echo "$missing" | grep -q Set-KerassItsm.ps1 && echo "$missing" | grep -c arranca || true)" 0 "sin la cuenta, el Compose adicional no arranca"
usual up -d api 2> /dev/null
docker stop -t 5 $api > /dev/null
# Cada prueba empieza de cero. Es la base de este proyecto de prueba, nunca la real.
{ echo "SET session_replication_role = replica; TRUNCATE organizations CASCADE; SET session_replication_role = DEFAULT;"; node $here/walkthrough/seed.js "$folder/data"; } | sql > /dev/null
docker start $api > /dev/null
docker exec $api cat /certificates/kerass.pem > "$folder/trusted.pem"

echo "2. Arranque con el Compose adicional, sin enlazar todavía"
if docker network inspect $link > /dev/null 2>&1; then docker network disconnect $link $nginx 2> /dev/null || true; fi
full up -d api itsm-proxy probe 2> /dev/null
until_ 40 ready 200 "API preparada"
until_ 20 reason initial "la API ha empezado en pausa"
same "$(full run --rm -T itsm-check > /dev/null 2>&1; echo $?)" 3 "itsm check avisa de que falta el enlace"
docker network connect --alias leviair-web $link $nginx

echo "3. Aislamiento"
same "$(docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}{{len .HostConfig.PortBindings}}' $proxy)" "$link ${test_project}_itsm 0" "el proxy solo está en sus dos redes y sin puertos"
same "$(docker network inspect -f '{{.Internal}}' $link ${test_project}_itsm | tr '\n' ' ')" "true true " "las dos redes son internas"
same "$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' $link | tr ' ' '\n' | sort | xargs)" "$proxy $nginx" "en el enlace solo están el proxy y nginx"
same "$(docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' $project-mysql-1 $project-php-1 | sort -u)" "${project}_leviair " "MySQL y PHP siguen solo en su red"
same "$(from_proxy leviair-web 80 "$(ip $nginx $link)" 80)" "sí sí" "el proxy alcanza nginx por nombre e IP"
# Las mismas direcciones responden desde dentro: así se sabe que el "no" es aislamiento y no una dirección mala.
inside() { docker exec $nginx sh -c "nc -z -w 3 $1 $2 2> /dev/null && echo sí || echo no"; }
for target in mysql:3306 php:9000; do
  name=${target%:*} port=${target#*:} address=$(ip $project-${target%:*}-1 ${project}_leviair)
  same "$(inside $name $port) $(inside "$address" $port)" "sí sí" "$name responde dentro de LEVIAIR"
  same "$(from_proxy $name $port $project-$name-1 $port "$address" $port)" "no no no" "el proxy no alcanza $name por nombre ni IP"
done
same "$(from_proxy "$(ip $nginx ${project}_leviair)" 80)" no "ni nginx por su dirección en la otra red"
same "$(from_proxy 1.1.1.1 443 example.com 443) $(docker exec $proxy ip route | grep -c default || true)" "no no 0" "el proxy no tiene salida a Internet"
same "$(from_proxy "$(ip $test_project-db-1 ${test_project}_data)" 5432 db 5432)" "no no" "ni alcanza la base de KERASS"
same "$(agent reach "$(ip $nginx $link):80" "$(ip $project-mysql-1 ${project}_leviair):3306" leviair-web:80 | grep -c ACCESIBLE || true)" 0 "KERASS no llega a LEVIAIR sin pasar por el proxy"
same "$(docker exec $nginx sh -c "nc -z -w 3 $(ip $api ${test_project}_itsm) 8443 2> /dev/null && echo sí || echo no")" no "LEVIAIR no alcanza la API de KERASS"
same "$(docker exec $proxy sh -c 'id -u; touch /etc/x 2> /dev/null && echo escribe; grep CapEff /proc/1/status | cut -f2' | xargs)" "101 0000000000000000" "el proxy no es root, no escribe y no tiene privilegios"

echo "4. TLS"
tls() { docker exec $probe curl -s --max-time 10 -o /dev/null "$@"; echo $?; }
same "$(tls --cacert /itsm-certificate/itsm-proxy.pem https://itsm-proxy:8443/)" 0 "certificado correcto, aceptado"
same "$(tls https://itsm-proxy:8443/)" 60 "sin confiar en él, rechazado"
same "$(tls --cacert /itsm-certificate/itsm-proxy.pem "https://$(ip $proxy ${test_project}_itsm):8443/")" 60 "con otro nombre, rechazado"
same "$(tls --cacert /certificates/trusted.pem https://itsm-proxy:8443/)" 60 "con otro certificado de confianza, rechazado"
same "$(ask GET /api/v1/auth/me -H 'Host: otro')" 404 "con otro Host, 404"
same "$(tls --tls-max 1.1 --cacert /itsm-certificate/itsm-proxy.pem https://itsm-proxy:8443/ | grep -c '^0$' || true)" 0 "TLS 1.1, rechazado"
same "$(full run --rm --no-deps -T -e SSL_CERT_FILE=/nonexistent itsm-check 2>&1 | grep -c 'su certificado no es válido' || true)" 1 "KERASS rechaza un proxy en el que no confía"
same "$(docker exec $api sh -c 'ls /itsm-certificate; ls /certificates' | xargs)" "itsm-proxy.pem kerass.key kerass.pem" "KERASS no recibe la clave del proxy"

echo "5. Rutas"
search='/api/v1/tickets?perPage=100&search=%5BKERASS-000000000000%5D'
before=$(tickets)
same "$(ask POST /api/v1/auth/login -H 'Content-Type: application/json' -d '{}')" 422 "login llega a LEVIAIR"
same "$(ask GET /api/v1/auth/me) $(ask GET /api/v1/tickets/catalog) $(ask GET "$search") $(ask POST /api/v1/tickets -H 'Content-Type: application/json' -d '{}')" "401 401 401 401" "las otras cuatro llegan y LEVIAIR pide sesión"
rejected=0
while read -r method path; do
  code=$(ask "$method" "$path"); [ "$code" = 404 ] || fail "$method $path: $code"; rejected=$((rejected + 1))
done <<'ROUTES'
GET /
GET /nginx-health
GET /api/v1/users
POST /api/v1/users
GET /api/v1/tickets
GET /api/v1/tickets/1
PATCH /api/v1/tickets/1
DELETE /api/v1/tickets/1
PUT /api/v1/tickets
POST /api/v1/tickets/
POST /api/v1/tickets?x=1
POST /api/v1/tickets/1/comments
GET /api/v1/auth/login
POST /api/v1/auth/logout
GET /API/V1/AUTH/ME
GET /api/v1/auth/me/
GET /api/v1/auth/me?x=1
GET //api/v1/auth/me
GET /api/v1/auth/../auth/me
GET /api/v1/auth/%6de
GET /api/v1/tickets?perPage=100&search=%5BKERASS-000000000000%5D&page=2
GET /api/v1/tickets?perPage=100&search=KERASS
GET /api/v1/tickets?perPage=100&search=%5BKERASS-00000000000a%5D
OPTIONS /api/v1/tickets
ROUTES
same $rejected 24 "24 variantes no permitidas, todas 404"
same "$(ask GET / --request-target http://mysql:3306/)" 404 "no sirve de proxy genérico"
same "$(docker exec $probe sh -c 'head -c 20000 /dev/zero > /tmp/big'; ask POST /api/v1/tickets --data-binary @/tmp/big)" 413 "más de 16 KiB, rechazado"

echo "6. itsm check"
check() { full run --rm --no-deps -T "$@" itsm-check 2> /dev/null; }
creations=$(seen create)
same "$(check)" "Conexión, cuenta y categoría correctas. No se ha creado ningún ticket." "autentica y encuentra la categoría"
same "$(check -e Itsm__CategoryId=99999 > /dev/null; echo $?)" 1 "detecta una categoría que no existe"
same "$(tickets) $(seen create)" "$before $creations" "no ha creado tickets ni lo ha intentado"

echo "7. En pausa, cero envíos"
[ "$(queue)" = ninguno ] || fail "la base de prueba ya se ha usado: vacíala antes de repetir"
requests=$(docker logs $proxy 2>&1 | grep -c 'itsm-proxy')
same "$(agent enroll)" "201 201 201 201 " "altas"
agent send 1 report-problems > /dev/null
same "$(queue)" "pending 2" "dos encargos en la cola"
sleep 12
quiet() { same "$(queue) $(docker logs $proxy 2>&1 | grep -c 'itsm-proxy') $(tickets)" "pending 2 $requests $before" "$1"; }
quiet "en pausa: ninguna petición a LEVIAIR"
docker restart -t 10 $api > /dev/null; until_ 40 ready 200 "API reiniciada"; sleep 12; quiet "tras reiniciarla, ninguna petición"

echo "8. Al reanudar solo sale lo nuevo, con el límite de 2 por hora"
admin itsm resume
sleep 12; quiet "lo acumulado queda retenido"
agent send 2 report-problems > /dev/null
until_ 40 queue "pending 2, sent 2" "los dos nuevos, enviados"
same "$(tickets)" $((before + 2)) "dos tickets en LEVIAIR"
held=$(admin ticket list | sed -n 's/^\([0-9a-f-]\{36\}\) .* retenido .*/\1/p')
same "$(echo "$held" | wc -w)" 2 "la lista muestra los dos retenidos"
for id in $held; do admin ticket release --ticket "$id" > /dev/null; done
sleep 12; same "$(queue) $(tickets)" "pending 2, sent 2 $((before + 2))" "autorizados, pero el límite por hora los detiene"

echo "9. Ningún reinicio ni recreación activa el envío"
# Cada arranque parte del peor caso: envío activo, cupo libre y dos encargos autorizados. Solo la pausa al arrancar impide que salgan.
docker kill $api > /dev/null
echo "UPDATE tickets SET sent_at = sent_at - interval '2 hours' WHERE state = 'sent'" | sql > /dev/null
requests=$(docker logs $proxy 2>&1 | grep -c 'itsm-proxy') sent=$(queue) created=$(tickets)
still() { until_ 20 reason started "$1: en pausa"; sleep 12; same "$(queue) $(docker logs $proxy 2>&1 | grep -c 'itsm-proxy') $(tickets)" "$sent $requests $created" "$1: ninguna petición"; }
active() { [ "$(reason)" = activo ] || admin itsm resume > /dev/null; same "$(reason)" activo "$1, con el envío activo"; }
active "muerte y arranque"; docker start $api > /dev/null; still "muerte y arranque"
docker stop -t 5 $api > /dev/null; active "arranque sin base de datos"
docker stop -t 10 $test_project-db-1 > /dev/null; docker start $api > /dev/null; sleep 4; docker start $test_project-db-1 > /dev/null; still "arranque sin base de datos"
docker stop -t 5 $api > /dev/null; active "recreación de la API"
full up -d --force-recreate --no-deps api 2> /dev/null; still "recreación de la API"
docker stop -t 5 $api > /dev/null; active "parada y arranque de todo"
full stop itsm-proxy db 2> /dev/null; full up -d api itsm-proxy 2> /dev/null; until_ 40 ready 200 "todo de nuevo en marcha"; still "parada y arranque de todo"
docker stop -t 5 $api > /dev/null; active "Compose habitual"
usual up -d --no-deps api 2> /dev/null; sleep 12
same "$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' $api | grep -c Itsm__ || true) $(queue) $(tickets)" "0 $sent $created" "con el Compose habitual, sin plataforma y sin envíos"
same "$(docker inspect -f '{{range $n, $_ := .NetworkSettings.Networks}}{{$n}} {{end}}' $api)" "${test_project}_data ${test_project}_default " "y sin camino hacia el proxy"
same "$(docker network inspect -f '{{range .Containers}}{{.Name}} {{end}}' $link | grep -c $nginx)" 1 "el enlace con nginx se conserva"

docker stop -t 5 $api > /dev/null; active "vuelta al Compose adicional"
full up -d --no-deps api 2> /dev/null; until_ 40 ready 200 "de nuevo con el Compose adicional"; still "tras volver a añadirlo"
admin itsm resume
until_ 40 queue "sent 4" "al reanudar salen los dos autorizados: solo los detenía la pausa"
same "$(tickets)" $((created + 2)) "sin duplicados"
admin itsm pause

echo "10. Registros"
{ secret KERASS_PASSWORD; sed -n 's/^KERASS_DB_.*=//p' "$folder/.env"; printf '%s\n' leviair-copia.example KERASS- kerass_agent_ "Puesto ficticio"; } > "$folder/private"
for name in itsm-proxy api; do same "$(docker logs $test_project-$name-1 2>&1 | grep -cFf "$folder/private" || true)" 0 "sin datos privados en los de $name"; done
docker logs $proxy 2>&1 | grep -o 'itsm-proxy .*' | sort | uniq -c
docker stats --no-stream --format '  {{.Name}} {{.MemUsage}}' $(docker ps -q --filter label=com.docker.compose.project=$test_project) $nginx
# Se deja todo parado y la copia como estaba. No se borra nada.
docker stop -t 10 $api $proxy $probe $test_project-db-1 > /dev/null
docker network disconnect $link $nginx
echo "Correcto: $count comprobaciones."
