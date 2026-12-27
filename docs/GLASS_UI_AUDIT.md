# Auditoría de UI de vidrio: qué aplica de las referencias y qué ya está

Escrito el 2026-12-01, al integrar en este fork las referencias de UI que salieron
del archivo de bookmarks. **No es una lista de deseos: la primera mitad es una
comprobación del código, con `file:line`.** Tres de las cinco ideas ya están
implementadas o las resuelve el sistema; lo que queda de verdad es la auditoría de
overlays y el criterio de paridad.

## 1. La regla del título de navegación — ya cumplida

La regla dice: en vidrio líquido **no uses título de navegación**, pon un botón en
la barra; así no queda la barra difuminada que se ve al hacer scroll.

`Tweak/Features/Navigation/GlassChrome.mm:682-698` ya hace exactamente eso: recoge
los botones de la barra (`YTKACEShareBarItems`, `YTKACECollectTopButtons`), los
mete en el vidrio (`YTKACEGlassInsideButton`) o los deja limpios
(`YTKACEClearInsideGlass`, `YTKACEQuietButton`), y apaga el fondo compartido del
sistema (`setHidesSharedBackground:NO`, `GlassChrome.mm:717-724`). No hay título
que quitar: la barra es de botones.

**Conclusión: nada que hacer.** Se apunta aquí para que no se «arregle» dos veces.

## 2. Elegir tinta clara u oscura muestreando el fondo — no aplica, y sería peor

La idea venía de `glasswork/adapt.js` (web): muestrear el fondo en una rejilla de
5×3 y elegir tinta clara u oscura **con histéresis** para que no parpadee al
cambiar el contenido de detrás.

En este proyecto **eso lo hace el sistema**. El vidrio se crea con
`UIGlassEffect` (`GlassChrome.mm:204-215`, `YTKACEMakeSettingsGlass`; y `:45` para la comprobación) en iOS 26, y
`UIGlassEffect` resuelve por sí solo el contraste del contenido que va encima.
Muestrear el fondo a mano y forzar `tintColor` en los controles de YouTube haría
dos cosas malas a la vez: pelear con el sistema y pisar el tinte de la app anfitriona.

**Conclusión: no se implementa.** En la web hay que resolverlo a mano porque el CSS
no sabe qué hay detrás; en iOS 26 eso ya está resuelto y duplicarlo sería el error.

## 3. Paridad con el vidrio de Apple — criterio, no código

De `onlymoein/liquidglass` lo único que se trae es su carpeta `parity/`: cómo se
comprueba que un efecto se **parece** al original. Aplicado aquí:

- La comparación no es «se ve bonito», es **captura contra captura**: el mismo
  control del sistema (barra de pestañas, hoja, menú) en la app de YouTube sin el
  tweak y con el tweak, a la misma anchura y con el mismo contenido detrás.
- Se compara en **tres estados**: fondo claro, fondo con miniatura de vídeo y fondo
  oscuro. El vidrio que solo aguanta un estado no está hecho.
- Se rechaza si el borde del vidrio se ve **dos veces** (el del sistema y el
  nuestro), que es el fallo clásico al superponer un `UIVisualEffectView`.

## 4. Auditoría de overlays — lo único que sí queda por hacer

Viene del prompt de @Kubai087 (archivo de bookmarks, ficha del 29-nov). No es
código: es una batería de fallos con números, que hay que ir a buscar **en el
dispositivo**. Números que se adoptan tal cual:

| Regla | Valor |
| --- | --- |
| Margen del overlay a la ventana | **16 pt** por cada lado, y además por debajo de la barra fija y de la barra inferior |
| Separación del menú a su disparador | **8 pt** |
| Si no cabe en el lado preferido | **voltear** al otro lado, luego **desplazar** dentro |
| Si sigue sin caber de alto | **limitar** a la altura disponible y **scroll interno** |
| Diálogos | título y barra de botones **fijos**; solo scrollea el contenido, con línea de 1 pt donde pasa por debajo |
| Recolocación | al **abrir**, al **scrollear**, al **cambiar de tamaño** y al **redimensionar la ventana** — no una vez sola |

Superficies de este proyecto que hay que recorrer con esa lista:

- `Tweak/UI/Notice.mm` — los avisos propios.
- Los popups de descarga y el mini reproductor (`Tweak/Features/Downloads/`).
- El vidrio de hojas (`GlassSheets*.mm`) y los menús que abre el tweak.
- Los ajustes propios (`Tweak/Settings/`), que usan `UIAlertController` y pickers.

Y los cinco casos que hay que provocar en cada uno, porque son los que rompen:
el **último renglón de una lista larga**, el **extremo derecho de la barra**, dentro
de un **panel que scrollea**, un **diálogo con su contenido más largo**, y **rotar
el teléfono** con el overlay abierto.

## 5. Lista de comprobación antes de dar por buena una pantalla

De `checklist.design`, en su parte de apps y móvil, reducida a lo que este proyecto
toca: zonas seguras respetadas arriba y abajo; nada tapado por la barra de pestañas
de vidrio; todo control alcanzable con un pulgar; texto que no se corta al cambiar
de tamaño de letra del sistema; y el modo oscuro probado **con** vidrio y **sin** él.

---

**Lo que queda pendiente y necesita un teléfono:** los puntos 4 y 5 no se pueden
cerrar leyendo código. Van con capturas antes/después, como el resto del proyecto.

## Resultados (2026-12-03)

Primera pasada de la tarea `docs/TASKS/glass-overlay-audit.md`, hecha **sobre el
código**, sin dispositivo. Las reglas numéricas se aplicaron donde el componente
decide su propio marco; en las superficies de Apple no hay nada que mover sin
pelear con el sistema.

| Superficie | Caso | Qué se vio | Qué se cambió | Evidencia |
| --- | --- | --- | --- | --- |
| Aviso propio (`Notice.mm`) | texto largo, rotación | Margen lateral de 14 pt, no los 16 pt de la regla | Ancho máximo a 16 pt por lado sobre el safe area; el banner se recoloca solo en cada layout | `Tweak/UI/Notice.mm:166` |
| Tarjeta de descarga (`DownloadProgressView.mm`) | extremo derecho, rotación, iPad | Margen de 12 pt y centrada sobre la ventana, ignorando el safe area lateral | 16 pt por lado sobre el safe area, ancho máximo 400, alineada al margen en iPad | `Tweak/Features/Downloads/DownloadProgressView.mm:176-186` |
| Hojas (`GlassSheetsNative.mm`) | dentro de panel que scrollea | No aplica | Son hojas del sistema: el tweak solo dibuja el vidrio dentro de su bounds, no decide el marco | `Tweak/Features/Navigation/GlassSheetsNative.mm:1105-1173` |
| Menús del tweak | separación al disparador, voltear | No aplica | Se abren con `UIAlertController`/`UIMenu`: ancla, volteo y desplazamiento los pone el sistema | `Tweak/Settings/*.mm` |
| Ajustes (`Tweak/Settings/`) | último renglón, diálogo largo | No aplica | Igual: celdas y alertas son del sistema | — |
| Hoja **Novedades** (`WhatsNew.mm`) | texto largo, rotación, pantallas bajas, iOS 27, estilo Clear | Ocupaba todo el alto y el ancho desde el safe top hasta el borde; en pantallas bajas el contenido quedaba cortado; con Clear el material oscuro y el scrim 0.56 la hacían ver negra | Tarjeta flotante con 16 pt sobre el safe area de la ventana (`window.safeAreaInsets`), ancho máximo 480 y alto máximo 780; altura según contenido con scroll interno de tarjetas, cabecera y pie fijos, línea de 1 pt y modo compacto; elige la ventana principal más grande; cabecera con `(Fork @PONCE54958)` y cambios agrupados por tema (Interfaz, Reproducción, Descargas, etc.) en tarjetas con varios puntos; Clear usa el vidrio claro fino sin material con scrim 0.22 y degradado de pie 0.42 | `Tweak/Features/Onboarding/WhatsNew.mm` |

En la hoja **Novedades**, el vidrio líquido sigue siempre el estilo
seleccionado (Frost, Clear, Dark o Custom) cuando está disponible, con un scrim
de contraste por estilo para que el texto y las tarjetas se lean sobre fondos
claros u oscuros, y un degradado de pie que deja ver el vidrio sin tapar el
botón Continuar; sin Liquid Glass mantiene el fondo oscuro opaco. **Clear** usa
el vidrio claro fino de Apple (estilo 1) sin material y un scrim ligero de 0.22
(con degradado de pie 0.42) para que se vea transparente y no negro; **Frost** y
**Custom** conservan material + vidrio, y **Dark** su tinte negro. La fila
**Novedades** de Ajustes (YTKACE y ajustes nativos) reabre la hoja bajo demanda.

Además, en el overlay del reproductor (misma familia de fallos):

- La cápsula de cada fila se acota a la banda de la fila; un frame leído a mitad de
  layout ya no puede cubrir el vídeo de vidrio.
- Los glifos propios se dibujan a 20 pt de alto (máximo 26 de ancho), la caja de
  cast, subtítulos y ajustes; el botón de calidad usa texto de 12 pt con dígitos
  monoespaciados.
- El vidrio de la fila funde con ella y **no** se redimensiona durante el fundido.

**Pendiente y no verificable aquí:** los cinco casos con captura en el teléfono
(último renglón, extremo derecho, menú dentro de panel que scrollea, diálogo largo,
rotación) y la paridad en los tres fondos. Sin esas capturas la tarea no se cierra.
