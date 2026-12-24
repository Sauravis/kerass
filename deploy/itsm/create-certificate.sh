#!/bin/sh
# Certificado del proxy, válido un año y solo para el nombre "itsm-proxy". No se instala en Windows.
# /key solo lo monta el proxy; /public lleva una copia del certificado, sin la clave, para quien se conecta.
# Con "renew" crea otro aunque el actual siga siendo válido.
set -eu
umask 077
if [ "${1:-}" = renew ] || ! openssl x509 -checkend 0 -noout -in /key/itsm-proxy.pem > /dev/null 2>&1 || [ ! -s /key/itsm-proxy.key ]; then
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 365 -subj /CN=itsm-proxy \
    -addext subjectAltName=DNS:itsm-proxy -addext basicConstraints=critical,CA:FALSE \
    -addext keyUsage=critical,digitalSignature -addext extendedKeyUsage=serverAuth \
    -keyout /key/new.key -out /key/new.pem 2> /dev/null
  # 101 es la cuenta sin privilegios de nginx: la única que puede leer la clave.
  chmod 755 /key
  chmod 444 /key/new.pem
  chown 101:101 /key/new.key
  mv -f /key/new.key /key/itsm-proxy.key
  mv -f /key/new.pem /key/itsm-proxy.pem
  echo "Certificado del proxy creado."
else
  echo "El certificado del proxy sigue siendo válido. No se ha cambiado."
fi
cat /key/itsm-proxy.pem > /public/new.pem
chmod 755 /public
chmod 444 /public/new.pem
mv -f /public/new.pem /public/itsm-proxy.pem
openssl x509 -enddate -noout -in /public/itsm-proxy.pem
