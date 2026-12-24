#!/bin/sh
# Se ejecuta una sola vez, al crear la base vacía. Es lo único que hace la cuenta "postgres".
set -eu
: "${KERASS_DB_OWNER_PASSWORD:?Falta deploy/.env}" "${KERASS_DB_API_PASSWORD:?Falta deploy/.env}" "${KERASS_DB_ADMIN_PASSWORD:?Falta deploy/.env}"

psql -v ON_ERROR_STOP=1 --username postgres --dbname postgres <<'SQL'
\getenv owner_password KERASS_DB_OWNER_PASSWORD
\getenv api_password KERASS_DB_API_PASSWORD
\getenv admin_password KERASS_DB_ADMIN_PASSWORD

-- Ninguna es superusuario ni puede saltarse la seguridad por filas.
CREATE ROLE kerass_owner LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS PASSWORD :'owner_password';
CREATE ROLE kerass_api   LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS PASSWORD :'api_password';
CREATE ROLE kerass_admin LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOBYPASSRLS PASSWORD :'admin_password';

-- Una consulta atascada o una transacción olvidada no deben ocupar la base para siempre.
ALTER ROLE kerass_api SET statement_timeout = '5s';
ALTER ROLE kerass_api SET idle_in_transaction_session_timeout = '10s';

CREATE DATABASE kerass OWNER kerass_owner;
REVOKE ALL ON DATABASE kerass FROM PUBLIC;
GRANT CONNECT ON DATABASE kerass TO kerass_api, kerass_admin;
REVOKE CONNECT ON DATABASE postgres FROM PUBLIC;
SQL
