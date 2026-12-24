#!/bin/sh
# Crea el certificado de desarrollo dentro de su volumen, una sola vez. La clave privada no sale de él.
set -eu
cd /certificates
if [ -s kerass.pem ] && [ -s kerass.key ]; then echo "El certificado ya existe. No se ha cambiado."; exit 0; fi

umask 077
dotnet dev-certs https --export-path /certificates/new.pem --format Pem --no-password > /dev/null
# La clave, primero: si algo se interrumpe, no queda un certificado sin ella.
mv new.key kerass.key
mv new.pem kerass.pem
echo "Certificado de desarrollo creado."
