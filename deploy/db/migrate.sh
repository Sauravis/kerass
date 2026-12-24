#!/bin/sh
# Aplica, en orden, las migraciones que falten. Cada una va en su propia transacción: o entera o nada.
# Con un nombre de archivo, se detiene después de esa migración. Solo lo usan las pruebas.
set -eu
psql -q -v ON_ERROR_STOP=1 -c "SET client_min_messages = warning" -c "CREATE TABLE IF NOT EXISTS schema_migrations (name text PRIMARY KEY, applied_at timestamptz NOT NULL DEFAULT now())"

for file in /db/migrations/*.sql; do
  name=$(basename "$file")
  if [ "$(psql -tA -v ON_ERROR_STOP=1 -c "SELECT count(*) FROM schema_migrations WHERE name = '$name'")" = 1 ]; then
    echo "$name: ya aplicada"
  else
    psql -q -v ON_ERROR_STOP=1 --single-transaction -f "$file" -c "INSERT INTO schema_migrations (name) VALUES ('$name')"
    echo "$name: aplicada"
  fi
  if [ "$name" = "${1:-}" ]; then break; fi
done
