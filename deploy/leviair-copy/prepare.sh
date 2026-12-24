#!/bin/bash
# Prepara la carpeta de la copia: código de LEVIAIR, claves ficticias y certificados. No arranca nada y no toca el LEVIAIR real, que solo lee.
# Uso, desde la raíz del repositorio y con Git Bash:  bash deploy/leviair-copy/prepare.sh <carpeta de LEVIAIR>
set -euo pipefail
export MSYS_NO_PATHCONV=1
source_dir=${1:?Indica la carpeta de LEVIAIR}
commit=b842aa617d8bee178e323f8792b4873c27e4c1b9
target="$(cygpath -m "$LOCALAPPDATA")/KERASS-leviair-copia"
[ ! -e "$target/ready" ] || { echo "La copia ya está preparada. No se ha cambiado nada."; exit 0; }
[ "$(git -C "$source_dir" rev-parse "$commit^{commit}")" = "$commit" ] || { echo "No está el commit esperado."; exit 1; }
mkdir -p "$target/leviair" "$target/certificates/proxy" "$target/certificates/api" "$target/walkthrough"

# Solo lo versionado: ni .env, ni adjuntos, ni datos. Sin convertir los finales de línea.
git -C "$source_dir" -c core.autocrlf=false archive "$commit" | tar -x -C "$target/leviair"
# Las dependencias no están en Git. Son solo librerías y deben ser las del commit.
cp -r "$source_dir/backend/vendor" "$target/leviair/backend/vendor"
(cd "$target/leviair/backend" && node -e '
const read = file => JSON.parse(require("fs").readFileSync(file)), key = p => p.name + p.version + (p.dist?.reference ?? "");
const lock = read("composer.lock"), have = new Set(read("vendor/composer/installed.json").packages.map(key));
const missing = [...lock.packages, ...lock["packages-dev"]].filter(p => !have.has(key(p)));
if (missing.length) { console.error("Dependencias distintas de composer.lock:", missing.length); process.exit(1); }
console.log("Dependencias comprobadas:", have.size);')

# Claves al azar, solo para esta copia. No se muestran.
umask 077
{ echo "COPY_DIR=$target"
  for name in DB_PASSWORD DB_ROOT_PASSWORD DB_APP_PASSWORD DB_RETENTION_PASSWORD ADMIN_PASSWORD KERASS_PASSWORD CONTROL_TOKEN; do echo "COPY_$name=$(openssl rand -hex 24)"; done
} > "$target/.env"

# Dos certificados propios. No se instalan en Windows: solo confían en ellos los contenedores de KERASS de pruebas.
certificate() { openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 90 -subj "/CN=$2" -addext "subjectAltName=DNS:$2" -keyout "$target/certificates/$1/$1.key" -out "$target/certificates/$1/$1.pem" 2>/dev/null; }
certificate proxy leviair-copia
certificate api api
cat "$target/certificates/proxy/proxy.pem" "$target/certificates/api/api.pem" > "$target/certificates/trusted.pem"
touch "$target/ready"
echo "Copia preparada."
