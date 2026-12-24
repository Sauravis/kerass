#!/bin/bash
# Pruebas de la integración contra la copia. Los argumentos pasan a xUnit; por ejemplo:  run-tests.sh -method '*429*'
. "$(dirname "$0")/common.sh"
enough_memory
bash $here/check-isolation.sh
# Sin borrar el contenedor al terminar: su salida queda como constancia.
dc run --name "$project-tests-$(date +%H%M%S)" --no-deps -T tests "$@"
