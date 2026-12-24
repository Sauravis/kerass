#!/bin/sh
# Solo para las pruebas: reproduce una base que ya tenía datos ficticios cuando llegaron las migraciones posteriores.
# UpgradeTests comprueba después que esos datos siguen iguales.
set -eu
sh /db/migrate.sh 0001_initial.sql

context="SELECT set_config('kerass.organization_id', '00000000-0000-4000-8000-0000000000a1', true), set_config('kerass.device_id', '00000000-0000-4000-8000-0000000000d1', true)"
PGUSER=kerass_admin PGPASSWORD=$KERASS_DB_ADMIN_PASSWORD psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -c "$context" \
  -c "INSERT INTO organizations (id, name, created_at) VALUES ('00000000-0000-4000-8000-0000000000a1', 'Anterior', '2026-01-01Z')" \
  -c "INSERT INTO devices (id, organization_id, alias, installation_id, created_at) VALUES ('00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000a1', 'Puesto anterior', '00000000-0000-4000-8000-0000000000e1', '2026-01-02Z')"
PGUSER=kerass_api PGPASSWORD=$KERASS_DB_API_PASSWORD psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -c "$context" \
  -c "INSERT INTO reports (organization_id, device_id, report_id, content_hash, schema_version, collected_at, overall_status, body) VALUES ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000d1', '00000000-0000-4000-8000-0000000000f1', sha256('anterior'), '1.0', '2026-01-03Z', 'ok', '{\"dato\": 1}')"

# Lo que añade la identidad: un código, una credencial y su entrada de auditoría.
sh /db/migrate.sh 0002_identity.sql
PGUSER=kerass_admin PGPASSWORD=$KERASS_DB_ADMIN_PASSWORD psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -c "$context" \
  -c "INSERT INTO enrollment_codes (organization_id, device_id, code_hash) VALUES ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000d1', sha256('codigo anterior'))" \
  -c "INSERT INTO audit_log (organization_id, device_id, action) VALUES ('00000000-0000-4000-8000-0000000000a1', '00000000-0000-4000-8000-0000000000d1', 'code.issued')"
PGUSER=kerass_api PGPASSWORD=$KERASS_DB_API_PASSWORD psql -q -o /dev/null -v ON_ERROR_STOP=1 \
  -c "SELECT enroll_device(sha256('codigo anterior'), '00000000-0000-4000-8000-0000000000e1', sha256('credencial anterior'))"

# Una organización con el envío activo, como permitía la 0004.
sh /db/migrate.sh 0004_tickets.sql
other="SELECT set_config('kerass.organization_id', '00000000-0000-4000-8000-0000000000a2', true), set_config('kerass.device_id', '', true)"
PGUSER=kerass_admin PGPASSWORD=$KERASS_DB_ADMIN_PASSWORD psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -c "$other" \
  -c "INSERT INTO organizations (id, name) VALUES ('00000000-0000-4000-8000-0000000000a2', 'Anterior con envío')"
PGUSER=kerass_api PGPASSWORD=$KERASS_DB_API_PASSWORD psql -q -o /dev/null -v ON_ERROR_STOP=1 --single-transaction -c "$other" \
  -c "INSERT INTO itsm_status (organization_id) VALUES ('00000000-0000-4000-8000-0000000000a2')"

sh /db/migrate.sh
# Repetirlo no debe cambiar nada.
sh /db/migrate.sh
