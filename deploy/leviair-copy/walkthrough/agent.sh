#!/bin/bash
# Hace de agente dentro de la red de KERASS de pruebas. Lo usa walkthrough.sh. Todo por HTTPS y comprobando el certificado.
cd /tmp
url=${API_URL:-https://api:8443}
# La API solo admite el nombre localhost. El certificado se comprueba con el nombre real, api.
request() { curl -s --max-time 30 --cacert /certificates/trusted.pem -H "Host: localhost" ${API_OPTIONS:-} "$@"; }
installation() { printf '%08x-0000-4000-8000-000000000001' "$1"; }
control() { curl -s --max-time 10 -H "X-Control-Token: $PROXY_CONTROL_TOKEN" "$@"; }
case $1 in
  ready) request -o /dev/null -w '%{http_code}' $url/health/ready;;
  enroll)
    i=0
    while read -r code; do
      i=$((i+1))
      request -o answer -w '%{http_code} ' -H "Authorization: Bearer $code" -H 'Content-Type: application/json' -d "{\"installation_id\":\"$(installation $i)\"}" $url/api/v1/agent/enroll
      sed 's/.*"credential":"\([^"]*\)".*/\1/' answer > credential$i
    done < /data/codes;;
  send) # equipo, ejemplo
    file=/contracts/examples/$3.json; [ -f "$file" ] || file=/data/$3.json
    sed -E "s/11111111-1111-4111-8111-111111111111/$(installation $2)/; s/(\"report_id\": *\")[^\"]*/\1$(cat /proc/sys/kernel/random/uuid)/; s/(\"collected_at\": *\")[^\"]*/\1$(date -u +%Y-%m-%dT%H:%M:%SZ)/" "$file" > report
    request -o /dev/null -w "equipo $2, $3: %{http_code}\n" -H "Authorization: Bearer $(cat credential$2)" -H 'Content-Type: application/json' --data-binary @report $url/api/v1/agent/reports;;
  fault) control -H 'Content-Type: application/json' -d "$3" http://leviair-copia:9100/faults/$2;;
  journal) control http://leviair-copia:9100/journal | grep -oE '"operation":"[a-z]+","status":[0-9]+' | sed -E 's/"operation":"([a-z]+)","status":/\1 /' | sort | uniq -c;;
  cli) # orden de la herramienta de administración
    shift; dotnet /src/src/Kerass.Admin/bin/Release/net10.0/Kerass.Admin.dll "$@" --organization aaaaaaaa-0000-4000-8000-000000000001;;
  release) # Una persona revisa y autoriza lo retenido.
    bash "$0" cli ticket list | sed -n "s/^\([0-9a-f-]\{36\}\) .* retenido .*/\1/p" | while read -r id; do bash "$0" cli ticket release --ticket "$id"; done;;
  reset) control -X POST http://leviair-copia:9100/reset;;
  reach) shift; for target in "$@"; do timeout 3 bash -c "exec 3<>/dev/tcp/${target/://}" 2>/dev/null && echo "$target: ACCESIBLE" || echo "$target: sin acceso"; done;;
esac
