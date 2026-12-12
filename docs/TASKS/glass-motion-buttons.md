# Tarea: el pulsado de los botones de vidrio

**Para quien la coja:** un bot con acceso a compilar y, para cerrar, a un teléfono.
Es trabajo de UI, encaja en Designer o en Coder. Dueña la superficie: quien toque
`GlassChrome.mm` reclama los ficheros como siempre.

**Nace de:** `docs/GLASS_MOTION_RULES.md`, que trae los números y su procedencia.
Esta tarea dice **dónde** se aplican, **cómo** se comprueba y qué no se toca.

**Estado (2026-12-12):** implementado el pulsado en `GlassChrome.mm`
(`YTKACEAttachPressMotion`, enganchado desde `YTKACEGlassInsideButton` y
`YTKACEApplyCapsuleGlassToButton`). Pendiente de la grabación en el teléfono y de
la fila con capturas; la compilación la valida el workflow.

---

## Qué hay que conseguir

Que un botón de vidrio **se sienta pulsado**: que encoja un poco al tocarlo y
vuelva solo. Nada más. No es rediseñar, no es añadir animaciones de entrada.

| Gesto | Duración | Escala |
|---|---:|---:|
| Pulsar | **90 ms** | **0,985** |
| Pasar el ratón (solo iPad, puntero) | 140 ms | 1,01 |
| Icono al pulsar | 80 ms | 0,96 |

Curva: `UIViewAnimationOptionCurveEaseOut`.

## Dónde

Las tres funciones que ya envuelven a los botones de vidrio, en
`Tweak/Features/Navigation/GlassChrome.mm`:

| Función | Línea de hoy | Qué hace |
|---|---:|---|
| `YTKACEQuietButton` | 534 | deja el botón del sistema sobrio |
| `YTKACEGlassInsideButton` | 682 | mete el vidrio dentro del botón |
| `YTKACEClearInsideGlass` | 716 | lo quita al desactivarse |

**La idea:** no añadir un gesto nuevo a cada botón, sino **engancharlo una vez** en
esas funciones, que ya pasan por todos. Un `UIControl` que encoja al
`TouchDown` y vuelva al `TouchUpInside`/`TouchUpOutside`/`TouchCancel`.

Aviso de esta casa: un `addTarget` repetido sobre el mismo selector rompería la
regla 1 de `TASKS/ios-material-integracion.md` (un hook por selector, una vez). Si
el botón ya tiene gestos del tweak (`OverlayButtonHost.mm:2126` y `:2186` usan
`TouchDown`), se compone con ellos, no se sustituyen.

## Qué NO se toca

- **Los muelles del editor de ajustes** (`YTKACEActionBarLayoutView.mm`, 0,2–0,42 s;
  `YTKACESettingsSearch.mm`, 0,9 s). Son animaciones de **disposición**, no de
  pulsado. Ya está escrito en `GLASS_MOTION_RULES.md`; cambiarlas rompe el arrastre.
- **Los botones del sistema** (los que YouTube crea): no se decora lo ajeno.
- **Los radios, la tipografía y los colores** de la especificación: no se copian.
- **Nada contra el repo original.**

## Cómo se comprueba

1. **Compila y las suites pasan:**
   ```sh
   python3 -m unittest discover -s Tests -v
   make package THEOS_PACKAGE_SCHEME=rootless
   ```
2. **En el teléfono, y esta es la prueba de verdad:** grabar la pantalla pulsando
   un botón de vidrio. A 60 fps, **90 ms son cinco fotogramas**; si el encogimiento
   se ve durante más de ~8, dura demasiado. El ojo detecta la diferencia entre 5 y
   12 fotogramas sin necesidad de medirla.
3. **Que no se quede encogido:** tocar, arrastrar el dedo fuera y soltar. El botón
   tiene que volver a su tamaño. Si se queda pequeño, falta el caso
   `TouchUpOutside`/`TouchCancel`.
4. Una captura antes y otra después, en la misma superficie.

## Qué hay que entregar

1. El cambio en una rama `feat/glass-press`, no en `main`.
2. Una fila nueva en `docs/GLASS_MOTION_RULES.md`, sección «Dónde encaja», diciendo
   **qué botones** quedaron cubiertos y con qué `file:line`.
3. La grabación de pantalla en `screenshots/motion/`, nombrada
   `press-<superficie>.mp4` o `.gif`.
4. Si un botón **no** se puede cubrir desde esas tres funciones (porque no pasa por
   ellas), se apunta en la misma fila con el motivo. Un «no aplica» sin motivo no
   vale.

## Cuándo se puede cerrar

Cuando los botones de vidrio que pasan por las tres funciones encojan en 90 ms,
vuelvan solos en los cuatro casos de toque, el build esté en verde y haya grabación
de al menos una superficie. Si algo queda fuera, está escrito con su motivo.
