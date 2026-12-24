#!/bin/bash
# Compila las imágenes de la prueba, sin red. Necesita kerass-tests:dev, la imagen de pruebas normal.
. "$(dirname "$0")/common.sh"
enough_memory
# La primera compila todo; las demás solo copian el resultado. El intermediario no cambia desde 3B.2 y conserva su etiqueta.
for name in tests api admin proxy; do
  case $name in tests) image=kerass-leviair-tests:3b3-prueba;; proxy) image=kerass-leviair-proxy:3b2-prueba;; *) image=kerass-$name:3b3-prueba;; esac
  if [ $name = proxy ] && docker image inspect $image > /dev/null 2>&1; then continue; fi
  docker build -q --pull=false --build-context contracts=contracts -f $here/Dockerfile --target $name -t $image server > /dev/null
  echo "$image"
done
