#!/bin/bash
# Arranca la copia de LEVIAIR y la base de KERASS de pruebas. Se puede repetir. No conecta nada con LEVIAIR ni con KERASS reales.
. "$(dirname "$0")/common.sh"
enough_memory
dc up -d --no-recreate mysql db; healthy mysql; healthy db
dc up -d --no-recreate php nginx; healthy php; healthy nginx

# La contraseña propietaria solo la recibe esta orden, y por el entorno: no aparece en la línea de comandos.
DB_PASSWORD=$(secret DB_PASSWORD) docker exec -e DB_PASSWORD $project-php-1 php vendor/bin/phinx migrate | tail -1
docker exec $project-mysql-1 sh /usr/local/bin/leviair-provision 2>/dev/null | grep -v omite
if [ "$(echo 'SELECT count(*) FROM users' | mysql_)" = 0 ]; then
  secret ADMIN_PASSWORD | docker exec -i $project-php-1 php bin/console app:create-admin --name="Administrador ficticio" --email=admin@leviair-copia.example --password-stdin
  ADMIN_PASSWORD=$(secret ADMIN_PASSWORD) KERASS_PASSWORD=$(secret KERASS_PASSWORD) docker exec -e ADMIN_PASSWORD -e KERASS_PASSWORD $project-php-1 php /create-account.php
fi
dc up -d --no-recreate --no-deps proxy
[ "$(echo "SELECT to_regclass('tickets') IS NOT NULL" | postgres_)" = t ] || dc run --name $project-migrate-$(date +%H%M%S) --no-deps -T migrate | tail -1
bash $here/check-isolation.sh
