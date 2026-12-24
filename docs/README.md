# `docs/` — qué hay aquí y por dónde empezar

> **Biblioteca central de referencias:** lo transversal de UI/UX de apps iOS vive también en
> la biblioteca privada [`PONCE54958/referencias`](https://github.com/PONCE54958/referencias),
> sección `apps-ios/`. Este repo se queda con lo operativo: las tareas, el estado y lo que
> toca a este código.

Este índice existe porque un documento que nadie encuentra no sirve. Si vienes a
trabajar en este repositorio, lee esta página primero: dice qué documento contesta
qué pregunta y cuál es el siguiente paso real.

## Para trabajar la interfaz

| Documento | Contesta |
|---|---|
| **[GLASS_UI_AUDIT.md](GLASS_UI_AUDIT.md)** | Qué de las referencias de UI de vidrio aplica aquí, qué **ya está hecho** (con `file:line`) y qué queda. Empieza por aquí: evita repetir trabajo. |
| **[GLASS_MATRIX.md](GLASS_MATRIX.md)** | La receta exacta por superficie y estilo: capas, orden, tags, constantes y dónde vive cada una. Se usa para detectar una superficie que se sale de la receta. |
| **[GLASS_MOTION_RULES.md](GLASS_MOTION_RULES.md)** | Los tiempos de interacción: 90 ms y escala 0,985 al pulsar, 140 ms al pasar el ratón (solo iPad), 120/80 ms en iconos. Y lo que **no** se copia (radios y tipografía de macOS). |
| **[TASKS/glass-motion-buttons.md](TASKS/glass-motion-buttons.md)** | La tarea abierta de los tiempos: 90 ms y 0,985 al pulsar los botones de vidrio, dónde se engancha una sola vez, qué no se toca y cómo se comprueba en el teléfono (cinco fotogramas a 60 fps). |
| **[TASKS/glass-overlay-audit.md](TASKS/glass-overlay-audit.md)** | La tarea abierta: los números de overlay (16 pt a la ventana, 8 pt al disparador, voltear → desplazar → limitar), las cinco superficies y los cinco casos que hay que provocar. **Su estado vive en la tabla de resultados de `GLASS_UI_AUDIT.md`.** |

## Para materiales y licencias

| Documento | Contesta |
|---|---|
| **[IOS_MATERIAL.md](IOS_MATERIAL.md)** | Qué del archivo de bookmarks sirve a este tweak, con **licencias comprobadas con la API**: qué entra y qué está vetado (sin licencia, GPL-3.0, otra pila). |
| **[TASKS/ios-material-integracion.md](TASKS/ios-material-integracion.md)** | Qué hacer con ese material, en cuatro piezas con criterio de cierre. La 1 y la 2 están hechas; la 3 (auditoría con WQGuard) no. |
| **[ASSET_PROVENANCE.md](ASSET_PROVENANCE.md)** | De dónde salió cada cosa copiada a este repo, con licencia, commit y fecha. **Si copias algo, se anota aquí** — y si solo citas valores, también. |
| **[CLEAN_ROOM.md](CLEAN_ROOM.md)** | La regla que separa lo que se copia de lo que solo se lee. |

## Para entender el tweak

| Documento | Contesta |
|---|---|
| **[FEATURE_MATRIX.md](FEATURE_MATRIX.md)** | Qué hace cada función, pieza por pieza. |
| **[COMPATIBILITY.md](COMPATIBILITY.md)** | Con qué versiones de iOS y de YouTube funciona. |
| **[PRIVACY.md](PRIVACY.md)** | Qué se guarda en el dispositivo: registro de diagnóstico, logs excluidos de backup y captura de crashes solo con Debug logs. |

## Las reglas que no están escritas en ningún otro sitio

1. **Un repo sin licencia no se copia.** En GitHub, sin licencia significa todos los
   derechos reservados, por muchos ficheros que tenga. Se lee, no se copia una línea.
2. **Los valores citados se anotan igual que el código copiado.** Un tiempo sacado de
   otro proyecto va a `ASSET_PROVENANCE.md` con su autor y su licencia.
3. **La marca pierde contra la app que hospeda.** Este tweak vive dentro de YouTube:
   radios, tipografía y colores son de YouTube, no de una especificación externa.
4. **Nada se abre contra el repo original.** Este trabajo vive solo en este fork.
5. **Un «no aplica» sin prueba no vale.** Si un caso de una tarea no se reproduce, se
   deja la captura o el `file:line` que lo demuestra.
6. **Una tarea se cierra por evidencia, no por tiempo.**

## Qué falta ahora mismo

- Las **cinco capturas del teléfono** de `glass-overlay-audit.md` (bloquean su cierre).
- Pasar **`WQGuard`** sobre un build y dejar el resultado en `docs/audit/`.
- Aplicar los tiempos de `GLASS_MOTION_RULES.md` a los botones de vidrio: tarea escrita en `TASKS/glass-motion-buttons.md`.
