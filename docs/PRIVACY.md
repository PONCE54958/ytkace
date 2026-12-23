# Privacidad y diagnóstico

YTKACE no tiene servicio de activación, analítica ni telemetría. Las
comprobaciones de actualizaciones y de novedades, cuando están activadas, piden
datos a GitHub; no envían datos del dispositivo.

## Registro de diagnóstico

- Se guarda **solo en el dispositivo**, en `Application Support/YTKACE/Logs`
  (con `Caches` como alternativa y `tmp` como último recurso).
- El directorio y los archivos de log están excluidos de las copias de seguridad
  de iCloud/iTunes.
- El registro básico de diagnóstico (por ejemplo, los trazos `[share]`) se
  escribe siempre para poder revisar un fallo desde Ajustes → **Registro de
  diagnóstico** (también en la sección nativa **Diagnostic Log**).
- Las líneas de depuración adicionales solo se escriben con **Debug logs**
  activado en esa pantalla.
- El botón de borrar elimina el log actual.

## Crash handler

- La captura de crashes (excepciones no controladas y señales como
  `SIGABRT`/`SIGSEGV`) está **desactivada** salvo que el usuario active
  **Debug logs**.
- Cuando está activa, el crash se escribe en `crash.log` junto al resto de
  logs con permisos `0600` (solo el usuario de la app), en modo append y
  excluido de copias de seguridad. Se encadenan los handlers previos de
  excepción y de señal para no interferir con el sistema.
- En el siguiente arranque, y solo si Debug logs sigue activado, el contenido de
  `crash.log` se incorpora al registro de diagnóstico y el archivo se elimina.
  Si Debug logs está desactivado, `crash.log` se borra sin incorporarlo.
- Al desactivar Debug logs se detiene la captura y se elimina `crash.log` en
  ese momento.
- El contenido del crash nunca sale del dispositivo.
