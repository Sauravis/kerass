#!/bin/bash
# Recorrido completo con procesos reales: informe por HTTPS -> KERASS -> intermediario -> LEVIAIR -> MySQL. Incluye muertes y reinicios.
# Dura unos ocho minutos, porque respeta las esperas reales de KERASS. Necesita la base de KERASS sin un recorrido anterior.
. "$(dirname "$0")/common.sh"
enough_memory
agent_name="$project-agent-$(date +%H%M%S)" api=$project-api-$(date +%H%M%S)
agent() { docker exec "$agent_name" bash /walkthrough/agent.sh "$@"; }
kerass() { echo "SELECT coalesce(string_agg(state || ' ' || n, ', ' ORDER BY state), 'ninguno') FROM (SELECT state, count(*) n FROM tickets WHERE organization_id = 'aaaaaaaa-0000-4000-8000-000000000001' GROUP BY state) x" | postgres_; }
leviair() { echo "SELECT count(*) FROM tickets WHERE title LIKE '%Puesto ficticio _'" | mysql_; }
fail() { echo "FALLO: $1"; docker stop -t 1 "$agent_name" "$api" > /dev/null; exit 1; }
# segundos, orden, resultado esperado, descripción
until_() { local start=$SECONDS; while [ "$($2 || true)" != "$3" ]; do [ $((SECONDS - start)) -lt "$1" ] || fail "$4: $($2)"; sleep 1; done; echo "  $4: correcto a los $((SECONDS - start)) s"; }
same() { [ "$1" = "$2" ] && echo "  $3: correcto ($1)" || fail "$3: $1, y se esperaba $2"; }

[ "$(echo "SELECT count(*) FROM organizations WHERE id = 'aaaaaaaa-0000-4000-8000-000000000001'" | postgres_)" = 0 ] ||
  { echo "Ya hubo un recorrido. Vacía antes la base de KERASS de pruebas: docker restart $project-db-1 && bash $here/start.sh"; exit 1; }
node $here/walkthrough/seed.js "$copy/walkthrough" | docker exec -i -e PGPASSWORD=prueba-administracion $project-db-1 psql -q -o /dev/null -h 127.0.0.1 -U kerass_admin -d kerass --single-transaction -v ON_ERROR_STOP=1
dc run -d --name "$agent_name" --no-deps --entrypoint sleep tests 1800 > /dev/null 2>&1
dc run -d --name "$api" --use-aliases --no-deps api > /dev/null 2>&1
before=$(leviair) started=$(date -u +%Y-%m-%dT%H:%M:%SZ)
until_ 40 "agent ready" 200 "API preparada"
agent cli itsm resume
bash $here/check-isolation.sh
echo "0. Lo que KERASS no puede alcanzar, por dirección IP"
address() { docker inspect -f "{{(index .NetworkSettings.Networks \"${project}_leviair\").IPAddress}}" $project-$1-1; }
unreachable=$(agent reach "$(address nginx):80" "$(address php):9000" "$(address mysql):3306" 1.1.1.1:443)
echo "$unreachable" | sed 's/^/  /'; ! echo "$unreachable" | grep -q ACCESIBLE || fail "aislamiento"
same "$(agent reach leviair-copia:8443)" "leviair-copia:8443: ACCESIBLE" "el intermediario sí responde"
agent reset; same "$(agent enroll)" "201 201 201 201 " "altas"

echo "1. Informe con advertencias, y otro con dos problemas críticos enviado tres veces"
agent send 2 report-warnings
for n in 1 2 3; do agent send 1 report-problems; sleep 1; done
until_ 60 kerass "sent 2" "dos problemas, dos tickets"
same "$(leviair)" $((before + 2)) "tickets en la copia"
echo "  peticiones y respuestas de LEVIAIR:"; agent journal

echo "2. KERASS muere con el ticket creado y sin saberlo; después se reinicia LEVIAIR entero"
agent fault create '{"Kind":5,"DelayMs":14000}'
agent send 3 report-problems
until_ 40 leviair $((before + 3)) "ticket creado, respuesta retenida"
docker kill $api > /dev/null; echo "  API muerta; encargos: $(kerass)"
docker stop -t 5 $project-nginx-1 $project-php-1 $project-mysql-1 > /dev/null
docker start $project-mysql-1 > /dev/null; healthy mysql
docker start $project-php-1 $project-nginx-1 > /dev/null; healthy php; healthy nginx
docker start $api > /dev/null; until_ 40 "agent ready" 200 "API de nuevo en marcha"
sleep 12; same "$(leviair)" $((before + 3)) "en pausa tras el reinicio: ningún ticket nuevo"
agent cli itsm resume
reviewed() { agent release > /dev/null; kerass; }
until_ 240 reviewed "sent 4" "recuperado"
same "$(leviair)" $((before + 4)) "tickets en la copia, sin duplicados"

echo "3. LEVIAIR sin base de datos: errores 5xx suyos"
agent reset; docker stop -t 5 $project-mysql-1 > /dev/null
agent send 4 report-problems
sleep 25; echo "  encargos: $(kerass)"; echo "  respuestas de LEVIAIR:"; agent journal
docker start $project-mysql-1 > /dev/null; healthy mysql
until_ 420 kerass "sent 6" "recuperado"
same "$(leviair)" $((before + 6)) "tickets en la copia, sin duplicados"

echo "4. El problema se resuelve: KERASS no toca los tickets"
state() { echo "SET SESSION group_concat_max_len = 1000000; SELECT md5(group_concat(concat_ws('|', id, status, updated_at, resolved_at, closed_at) ORDER BY id)) FROM tickets" | mysql_; }
first=$(state); agent reset
agent send 1 report-ok; sleep 2; agent send 1 report-ok
same "$(echo "SELECT count(*) FROM incidents WHERE device_id = 'bbbbbbbb-0000-4000-8000-000000000001' AND severity = 'critical' AND resolved_by = 'reports'" | postgres_)" 2 "incidencias cerradas en KERASS"
sleep 15; same "$(state)" "$first" "tickets de LEVIAIR sin cambios"
same "$(agent journal)" "" "peticiones a LEVIAIR: ninguna"

echo "5. Registros de la API"
docker logs --since "$started" $api 2>&1 | grep -oE 'Ticket: resultado [a-z_]+' | sort | uniq -c
# Las claves se buscan sin mostrarlas. nginx y PHP anotan la dirección de cada búsqueda, que incluye la referencia: es de LEVIAIR y se descarta.
{ secret KERASS_PASSWORD; secret CONTROL_TOKEN; printf '%s\n' kerass_agent_ kerass_enroll_ prueba-api leviair-copia.example KERASS- -4000-8000- "Puesto ficticio"; } > "$copy/walkthrough/private"
for name in api proxy nginx php mysql db; do
  same "$(docker logs $([ $name = api ] && echo "$api" || echo $project-$name-1) 2>&1 | { if [ $name = nginx ] || [ $name = php ]; then grep -vE 'GET /(api/v1/tickets|index.php)\?'; else cat; fi; } | grep -cFf "$copy/walkthrough/private" || true)" 0 "secretos en los registros de $name"
done
docker stats --no-stream --format '  {{.Name}} {{.MemUsage}}' $(docker ps -q --filter label=com.docker.compose.project=$project)
docker stop -t 5 "$agent_name" "$api" > /dev/null
echo "Recorrido correcto."
