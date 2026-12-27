# Matriz de vidrio de YTKACE

Esta matriz es la referencia única de qué capas debe tener cada superficie en cada
estilo. Los cuatro valores de `YTKACEGlassStyle` se guardan tal cual en
`YTKACE.Preference.Glass.PlayerStyle` y no se reordenan:

| Valor | Estilo | Base |
| --- | --- | --- |
| 0 | Frost | Vidrio nativo por defecto + material `UIBlurEffectStyleSystemMaterial` |
| 1 | Clear | `UIGlassEffect` estilo 1 (vidrio claro y fino), sin material |
| 2 | Dark | Vidrio normal + tinte negro 0.45, sin material; fondo negro 0.34 |
| 3 | Custom | Clear + material + tinte del slider (`look * 0.30`) |

Las constantes y los efectos viven en `Tweak/UI/GlassRecipe.mm`
(`Tweak/UI/GlassRecipe.h`). Ninguna otra unidad debe repetir los tags ni los
alfas:

| Constante | Valor | Uso |
| --- | --- | --- |
| `YTKACEGlassViewTag` | `0x59474C53` | `UIVisualEffectView` de vidrio propio |
| `YTKACEMaterialViewTag` | `0x594D4154` | capa de material (`UIBlurEffectStyleSystemMaterial`) |
| `YTKACEBackdropScrimTag` | `0x59544B` | scrim antiguo de fondo; se retira si existe |
| `YTKACETintViewTag` | `0x59544E` | tinte negro de popover |
| `YTKACEContrastScrimTag` | `0x594E5343` | scrim de contraste bajo texto blanco |
| `YTKACEPanelContrastScrimAlphaForStyle` | `0.40` (0.00 en Dark) | scrim de paneles/avisos cortos |
| `YTKACEDensePanelContrastScrimAlphaForStyle` | `0.56` Frost / `0.22` Clear / `0.28` Dark / `0.56–0.36` Custom | scrim de hojas con texto denso (Novedades) |
| `YTKACEDarkGlassTintAlpha` | `0.45` | tinte negro dentro de `UIGlassEffect` en Dark |
| `YTKACECustomTintStrength` | `0.30` | multiplicador del slider Custom |
| `YTKACEDarkGlassBackgroundAlpha` | `0.34` | fondo del panel en Dark |
| `YTKACEPopoverDarkOverlayAlpha` | `0.34` | capa negra sobre popovers del sistema en Dark |

> Los tags `0x59544B50` y `0x59544B51` de `GlassChrome.mm` son marcas
> independientes de espejo/acompañante, no el scrim de fondo. No se mezclan con
> `0x59544B`.

## Superficie por estilo

Capas ordenadas de atrás hacia delante; el contenido de la superficie siempre
queda encima. «Material» es una capa `UIVisualEffectView` con
`UIBlurEffectStyleSystemMaterial`; «vidrio» es una capa con `UIGlassEffect`.

| Superficie | 0 Frost | 1 Clear | 2 Dark | 3 Custom |
| --- | --- | --- | --- | --- |
| **Paneles propios**: avisos, toasts, popups, alertas, Gemini/engagement y hojas con vidrio propio (`Notice.mm`, `GlassSheetsNative.mm`) | material (alfa 1) → vidrio `style 0` sin tinte | vidrio `style 1` (claro) sin tinte; **sin material** | vidrio `style 0` con tinte negro 0.45 → fondo del panel negro 0.34; **sin material** | material (alfa 1) → vidrio `style 0` con tinte negro `look * 0.30` |
| **Controles y cromo**: botones del reproductor, filas, barra superior, barra de pestañas, overlay/Duo, botones de descarga (`PlayerGlass.mm`, `GlassChrome.mm`, `TabBarHooks.mm`, `DuoDeskPanel.mm`, `OverlayButtonHost.mm`, `YTKACEDownloadPlayerController.mm`) | vidrio `style 0` sin tinte | vidrio `style 1` sin tinte | vidrio `style 1` con tinte negro 0.45 | vidrio `style 1` con tinte negro `look * 0.30` |
| **Hojas nativas de YouTube y Share no-popover** (`GlassSheetsNative.mm`) | conserva el vidrio nativo de iOS; en Share, si detecta vidrio del sistema lo reutiliza y solo limpia rellenos opacos (sin ocultar vistas); si no, pinta el panel Frost | vidrio propio de panel Clear (estilo 1, sin material) → contenido; retira backdrops/rellenos del sistema sin ocultar vistas | fondo negro 0.34 → vidrio propio de panel Dark con tinte 0.45 (sin material) → contenido; retira backdrops/rellenos del sistema | material → vidrio propio de panel Custom con tinte `look * 0.30` → contenido; retira backdrops/rellenos del sistema |
| **Popovers con vidrio del sistema** (p. ej. Share presentado como popover) (`YTKACEApplyPopoverStyle`) | vidrio del sistema intacto, sin capas extra | vidrio del sistema → material → contenido, sin tinte | vidrio del sistema → capa negra 0.34 → contenido; fondo del target negro 0.34; sin material | vidrio del sistema → material → capa negra `look * 0.30` → contenido |
| **Menús nativos `UIMenu` y hoja propia de filas** (`GlassSheetsMenus.mm`, `GlassSheetsRowSheet.mm`) | vidrio del sistema; el tweak no pinta capas propias | vidrio del sistema; el tweak no pinta capas propias | vidrio del sistema; el tweak no pinta capas propias | vidrio del sistema; el tweak no pinta capas propias |

Notas de implementación:

- En paneles y hojas propias el material va **debajo** del vidrio y el vidrio
  **debajo** del contenido. En Clear no se crea material: el panel usa el vidrio
  claro de Apple (estilo 1) para no convertirse en una tarjeta negra. En Dark
  tampoco se crea material; se retiran los blur del sistema y el panel lleva su
  fondo negro 0.34 para que no se aclare.
- En popovers las capas extra van **encima** del vidrio del sistema, porque ese
  vidrio es la base de Apple y no se edita; el contenido sigue encima de todo.
- El popup propio (`YTKACEShowGlassPanel`) añade un scrim de contraste 0.40
  (`YTKACEContrastScrimTag`) bajo el texto blanco en Frost, Clear y Custom;
  Dark ya lleva su tono negro.
- La hoja **Novedades** (`WhatsNew.mm`) aplica siempre la receta de panel del
  estilo seleccionado cuando Liquid Glass está disponible, sin depender del
  interruptor genérico de avisos: Frost usa material + vidrio con un scrim de
  contraste 0.56; Clear usa el vidrio claro fino (estilo 1) **sin material** con
  un scrim ligero de 0.22 para que no se vea negra ni tintada; Dark usa su fondo
  negro 0.34 + tinte 0.45 con un scrim más ligero de 0.28; Custom usa material +
  vidrio con el tinte del slider y un scrim que baja de 0.56 a 0.36 según el
  slider. El pie fijo (Continuar + Versiones) funde las tarjetas con un degradado
  negro derivado de ese scrim en vez de un fondo opaco, para dejar ver el vidrio
  sin perder legibilidad; en Clear el degradado baja a 0.42 para conservar el
  vidrio claro, y si no hay vidrio disponible se usa el fondo oscuro opaco 0.065.
  Es una tarjeta flotante con 16 pt de margen sobre el safe area de la ventana,
  ancho máximo 480 pt y alto máximo 780 pt: la cabecera y el pie quedan fijos,
  las tarjetas scrollean dentro y la altura se adapta al contenido; en pantallas
  bajas o en horizontal se compacta. Bajo el título muestra
  `(Fork @PONCE54958)` y agrupa los cambios por tema (Interfaz, Reproducción,
  Descargas, etc.) en tarjetas con varios puntos, en lugar de una tarjeta por
  cambio; las líneas técnicas del pie de la release no se muestran en Problemas
  conocidos. La fila **Novedades** de Ajustes (en YTKACE y en los ajustes nativos
  de YouTube) vuelve a abrir esta hoja bajo demanda, aunque ya se haya visto en
  este build.
- Nunca se oculta una vista para que aparezca el vidrio: Share y las hojas
  retiran efectos y rellenos del sistema, dejando visibles filas, botones y
  etiquetas.
- Si `UIGlassEffect` no existe (iOS anterior a 26), no se pinta vidrio propio;
  las superficies conservan su aspecto nativo. En controles, si el estilo 1 no
  está disponible se vuelve al estilo 0 antes de desistir.
- El preview del slider Custom en Ajustes usa
  `YTKACEGlassEffectForStyle(YTKACEGlassStyleCustom)` para mostrar el mismo
  vidrio y tinte que el estilo real, y se actualiza en vivo al mover el slider
  (0.00–1.00, paso 0.01).

## Dónde mirar

- Receta y constantes: `Tweak/UI/GlassRecipe.mm`.
- Paneles y popup propio: `Tweak/UI/Notice.mm`.
- Hojas nativas, Share y popovers: `Tweak/Features/Navigation/GlassSheetsNative.mm`.
- Utilidades compartidas de hojas: `Tweak/Features/Navigation/GlassSheets.mm`.
- Menús nativos: `Tweak/Features/Navigation/GlassSheetsMenus.mm`.
- Hoja propia de filas: `Tweak/Features/Navigation/GlassSheetsRowSheet.mm`.
- Controles del reproductor y chrome: `Tweak/Features/Playback/PlayerGlass.mm`,
  `Tweak/Features/Navigation/GlassChrome.mm` y `Tweak/Features/Navigation/TabBarHooks.mm`.
- Paridad y checklist visual: `docs/GLASS_UI_AUDIT.md` y
  `docs/GLASS_MOTION_RULES.md`.
