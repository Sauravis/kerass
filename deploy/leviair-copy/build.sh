#!/bin/bash
# Compila las tres imágenes de la prueba, sin red. Necesita kerass-tests:dev, la imagen de pruebas normal.
. "$(dirname "$0")/common.sh"
enough_memory
# La primera compila todo; las otras dos solo copian el resultado.
for name in tests proxy api; do
  image=$([ $name = api ] && echo kerass-api || echo kerass-leviair-$name)
  docker build -q --pull=false --build-context contracts=contracts -f $here/Dockerfile --target $name -t $image:3b2-prueba server > /dev/null
  echo "$image:3b2-prueba"
done
