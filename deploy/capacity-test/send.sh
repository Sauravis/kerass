#!/bin/sh
# Envía informes ficticios a la API de su misma red y escribe "código segundos" por cada uno.
#   send.sh new      uno nuevo por cada línea "credencial instalación" que reciba. Los guarda en /tmp/reports.
#   send.sh again    repite los guardados, con los mismos bytes.
set -eu
mkdir -p /tmp/reports
post() {
    printf 'header = "Authorization: Bearer %s"\n' "$2" | curl -sS -K - --cacert /certificates/kerass.pem --max-time 20 \
        -H 'Content-Type: application/json' --data-binary "@$1" -o /dev/null -w '%{http_code} %{time_total}\n' \
        https://localhost:8443/api/v1/agent/reports || true
}
if [ "$1" = again ]; then
    for file in /tmp/reports/*.json; do post "$file" "$(cat "${file%.json}.key")"; done
else
    while read -r key installation; do
        id=$(cat /proc/sys/kernel/random/uuid)
        sed -e "s/00000000-0000-4000-8000-000000000001/$id/" -e "s/11111111-1111-4111-8111-111111111111/$installation/" \
            -e "s/2027-01-15T09:30:00Z/$(date -u +%Y-%m-%dT%H:%M:%SZ)/" /examples/report-ok.json > "/tmp/reports/$id.json"
        printf '%s' "$key" > "/tmp/reports/$id.key"
        post "/tmp/reports/$id.json" "$key"
    done
fi
