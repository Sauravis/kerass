# KERASS

La referencia funcional del proyecto es la visión:

@docs/VISION.md

## Estado actual

- **Implementado:** fase 1, el agente de diagnóstico local en PowerShell (`agent/`).
- **Fase 1 cerrada documentalmente.**
- **Fase 2 cerrada documentalmente (D-33):** laboratorio montado y agente validado en Windows 10 22H2 con PowerShell 5.1 y 7.6.6. Resultados y limitaciones en `docs/AGENTE-POWERSHELL.md`.
- **Pruebas automáticas:** 125 correctas en PowerShell 5.1; 124 correctas y 1 omitida en la 7.6.6, porque el disco virtual no admite una consulta.
- **No validado en Windows 11:** aplazado hasta disponer de hardware compatible, sin eludir sus requisitos (D-32). No afirmar lo contrario hasta tener resultados.
- **Sin implementar:** las fases 3 a 5 y el panel. La fase 3 no está autorizada. Los documentos de `docs/architecture/` describen un diseño, no funciones existentes.

La hoja de ruta oficial tiene **cinco fases** y está en la visión. El diseño es trabajo preparatorio, no una fase. La fase 3 incluirá un servicio central mínimo, solo como orientación: no diseñarlo ni desarrollarlo hasta que se autorice. El panel no tiene fase asignada.

Guía del agente: `docs/AGENTE-POWERSHELL.md`. Decisiones y diferencias entre diseño y código: `docs/architecture/DECISIONS.md`.

## Qué se puede hacer

- **Permitido:** mantener el agente existente: corregir errores, mejorar sus pruebas y su documentación.
- **Requiere autorización previa del usuario:** iniciar otra fase, añadir funcionalidades importantes, recopilar datos nuevos, cambiar el contrato JSON, instalar dependencias o modificar decisiones de arquitectura aprobadas.
- No cambiar las cinco fases ni su orden.

## Seguridad y privacidad

- El agente solo lee: no repara, no modifica el equipo y no ejecuta comandos recibidos de fuera.
- No necesita permisos de administrador y no envía el informe a ningún sitio.
- El informe no incluye nombres de equipo o usuario, direcciones IP o MAC, números de serie, rutas, líneas de comandos, contenido de eventos ni credenciales.
- Los campos nuevos quedan excluidos por defecto: solo salen los de la lista permitida en `agent/src/Kerass.Report.psm1`.
- No subir informes reales al repositorio, que es público. Los ejemplos de `contracts/examples/` son ficticios.

## Reglas de trabajo

- No crear ramas, commits, etiquetas ni releases, ni hacer push, sin consultar antes.
- No modificar LEVIAIR ni otros repositorios.
- No presentar como terminado o probado lo que no lo está, tampoco en el README.
- Tras cambiar el agente, ejecutar `.\agent\tests\Invoke-KerassTests.ps1` y comunicar el resultado real.
- Guardar los archivos `.ps1` y `.psm1` en UTF-8 con BOM: PowerShell 5.1 lo necesita para leer bien las tildes.
- La documentación se escribe en español.
