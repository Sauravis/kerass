# Lo que comparten los demás scripts. Se ejecutan desde la raíz del repositorio, con Git Bash.
set -euo pipefail
export MSYS_NO_PATHCONV=1
copy="$(cygpath -m "$LOCALAPPDATA")/KERASS-leviair-copia"
here=deploy/leviair-copy
project=kerass-leviair-copia
[ -f "$copy/ready" ] || { echo "Falta la copia: ejecuta antes prepare.sh"; exit 1; }
dc() { docker compose --env-file "$copy/.env" -f $here/compose.yaml "$@"; }
secret() { sed -n "s/^COPY_$1=//p" "$copy/.env"; }
healthy() { for n in $(seq 1 90); do [ "$(docker inspect -f '{{.State.Health.Status}}' "$project-$1-1")" = healthy ] && return; sleep 2; done; echo "$1 no responde"; exit 1; }
# Las consultas llegan por la entrada; la contraseña no sale del contenedor.
mysql_() { docker exec -i $project-mysql-1 sh -c 'MYSQL_PWD="$MYSQL_ROOT_PASSWORD" exec mysql -uroot --default-character-set=utf8mb4 -N -B leviair'; }
postgres_() { docker exec -i $project-db-1 psql -U postgres -d kerass -At -v ON_ERROR_STOP=1; }
memory() { powershell -NoProfile -Command "[math]::Round((Get-CimInstance Win32_OperatingSystem).FreePhysicalMemory/1KB)" | tr -d '\r'; }
# Con menos de 1,8 GiB libres no se empieza nada intenso.
enough_memory() { local free; free=$(memory); echo "RAM libre: $free MiB"; [ "$free" -ge 1844 ] || { echo "No hay memoria suficiente: se detiene."; exit 1; }; }
