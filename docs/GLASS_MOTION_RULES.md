# Reglas de movimiento del vidrio (valores de la especificación)

Escrito el 2026-12-11. Los **valores** vienen de
[`Duoasa/Liquid-Glass-Design-Spec`](https://github.com/Duoasa/Liquid-Glass-Design-Spec)
(MIT), cuyo `tokens.json` es legible por máquina. **No se copia código**: se citan
números y se traducen a lo que este repo puede hacer.

## Qué sí se aplica

### Pulsar (todas las plataformas)

| Valor | De la especificación | En UIKit |
|---|---|---|
| Duración | **90 ms** | `animateWithDuration:0.09` |
| Escala | **0,985** | `CGAffineTransformMakeScale(0.985, 0.985)` |
| Curva | `easeOut` | `UIViewAnimationOptionCurveEaseOut` |

Un botón que encoge un 1,5 % en 90 ms se siente pulsado sin parecer que rebota.

### Pasar el ratón (solo iPad y puntero)

| Valor | De la especificación | Nota |
|---|---|---|
| Duración | **140 ms** | Solo con `UIPointerInteraction`; en iPhone no existe el gesto |
| Escala | **1,01** | Idem |

En iPhone esto no se implementa: no hay ratón. Si algún día se añade soporte de
puntero, estos son los valores.

### Iconos

| Gesto | Duración | Escala |
|---|---:|---:|
| Pasar el ratón | 120 ms | 1,04 |
| Pulsar | 80 ms | 0,96 |

Los iconos admiten algo más de movimiento que el texto porque su masa visual es
menor.

### Desplegables y hojas

Curva `cubic-bezier(0.22, 1, 0.36, 1)`, que en UIKit es
`kCAMediaTimingFunctionEaseOut` con una duración de ~250 ms. Es una salida rápida
y un frenado largo: se siente ágil sin rebotar.

### Desenfoque que crece con la distancia que recorre

Un desenfoque fijo es siempre el mismo error: emborrona el movimiento corto y se
queda corto en el largo. Debe escalar con lo que el elemento viaja.

| Distancia | Desenfoque |
|---|---:|
| Un salto de una pestaña | **1,33 px** |
| Tres pestañas | **4 px** (el tope) |
| Pico | a **mitad** de un muelle de **530 ms**, sin rebote |

Medido por `@vaunblu` en su laboratorio (`lab.vaunb.lu/blur-distance`). El pico a
mitad del recorrido es lo que lo hace sentir físico: desenfocar al principio
parece que la pantalla se empaña; al final, que llega tarde.

**Dónde:** en la transición de la barra superior al hacer scroll y en el paso entre
pestañas, donde el vidrio ya existe.

### Alinear iconos y texto

Dos reglas cortas que arreglan la mayoría de las filas torcidas:

1. **Centrar el icono ópticamente, por su peso y su tamaño, no por su caja.** Un
   triángulo de reproducción dentro de una caja cuadrada se ve desplazado a la
   izquierda aunque esté centrado al píxel.
2. **Cuando el texto de al lado envuelve, `align-items: center` hunde el icono.**
   Se fija a la primera línea con
   `margin-top: calc((1lh - 1em) / 2)`.

**Dónde:** las celdas de `Tweak/Settings/` y los avisos de `Notice.mm`. En UIKit la
segunda regla se resuelve con `NSBaselineOffsetAttributeName` o alineando por la
línea base, no por el centro de la vista.

## Qué NO se aplica, y por qué

- **La escala de radios (8, 10, 12, 14, 16, 22, 24, 26 px).** Es cromo de macOS.
  Este tweak vive dentro de YouTube y sigue su forma; imponer radios propios
  chocaría con la app que lo hospeda.
- **La escala tipográfica de la especificación.** Es de una app de escritorio;
  aquí el texto lo pone YouTube.
- **Los colores.** No se copian: el vidrio toma el color de lo que tiene detrás.

## Dónde encaja en este repo, y qué no se toca

| Zona | Qué se hace |
|---|---|
| Botones propios en vidrio (`GlassChrome.mm`, `GlassSheets.mm`, popups del reproductor) | **Hecho:** `YTKACEAttachPressMotion` en `GlassChrome.mm` engancha `TouchDown`/`TouchUp*` una sola vez por control; 90 ms y 0,985 en el botón, 80 ms y 0,96 en el icono. Se aplica desde `YTKACEGlassInsideButton` y `YTKACEApplyCapsuleGlassToButton` (incluye el chip «Cuentas»). Los botones del sistema de YouTube que solo pasan por `YTKACEQuietButton` no se animan. |
| `Notice.mm` | El aviso aparece con la curva de desplegable; no se le pone escala |
| Ajustes propios (`Tweak/Settings/`) | **No se toca**: sus muelles de 0,2–0,9 s son de un editor de disposición, no de pulsado de botón. Cambiarlos rompería la sensación de arrastre |

**Lo que ya existe y no se duplica:** `YTKACEActionBarLayoutView.mm` anima con
muelles de 0,2 a 0,42 s y `YTKACESettingsSearch.mm` con 0,9 s. Son animaciones de
**disposición** (reordenar zonas, abrir una búsqueda), no de pulsado. Conviven con
estas reglas sin conflicto; si alguna se cambia, es por su propio motivo.

## Cómo se comprueba

1. Compila y las suites pasan: `python3 -m unittest discover -s Tests -v` y
   `make package THEOS_PACKAGE_SCHEME=rootless`.
2. En el teléfono: pulsar un botón de vidrio y grabar la pantalla. 90 ms a 60 fps
   son **cinco fotogramas**; si se ve el encogimiento durante más de ~8, dura
   demasiado.
3. Y lo de siempre: una captura antes y otra después, en la misma superficie.

## Procedencia

Valores citados de `Duoasa/Liquid-Glass-Design-Spec` (MIT). El desenfoque por
distancia (1,33 px / 4 px / muelle de 530 ms) y las dos reglas de alineación vienen
de `lab.vaunb.lu/blur-distance` y de las notas de `@nexvyn`, ambos publicados como
material abierto sin repositorio: **se citan números y reglas, no se copia código**. **No se ha copiado
ningún fichero del proyecto**: `tokens.json` se leyó para tomar las cifras, y la
traducción a UIKit es de este repo. Si se quisiera traer su `tokens.json` tal
cual, se añadiría a `docs/vendor/` con su licencia, como la skill de Logos.
