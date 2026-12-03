# Tarea: auditoría de overlays del vidrio

**Para quien la coja:** un bot con acceso a compilar y a un dispositivo (o a alguien
que tome las capturas). Dueño libre: es una tarea de UI, encaja en Designer o en Coder.
Escrita el 2026-12-03. Nace de `docs/GLASS_UI_AUDIT.md`, que explica el porqué — léelo
primero, son 5 minutos, y evita repetir trabajo ya descartado.

**Estado:** nada implementado. Lo que hay es el criterio y los números.

## Qué hay que conseguir

Que ninguna superficie de vidrio del tweak se rompa en los casos límite. No es
rediseñar: es encontrar dónde se sale de la ventana, se corta o se queda tapado, y
arreglar **la causa en el componente**, no el síntoma en una pantalla.

Los números se adoptan tal cual, no se negocian:

| Regla | Valor |
| --- | --- |
| Margen del overlay a la ventana | **16 pt** por lado, y además por debajo de la barra fija y de la barra inferior |
| Separación del menú a su disparador | **8 pt** |
| Si no cabe en el lado preferido | **voltear** al otro lado, después **desplazar** dentro |
| Si sigue sin caber de alto | **limitar** a la altura disponible y **scroll interno** |
| Diálogos | título y barra de botones fijos; solo scrollea el contenido, con línea de 1 pt donde pasa por debajo |
| Recolocación | al abrir, al scrollear, al cambiar de tamaño y al cambiar el tamaño de la ventana — no una vez sola |

## Superficies que hay que recorrer

Una por una, en este orden. Si una resulta ser de Apple y no del tweak, se apunta
como «no aplica» **con el motivo**, y se pasa a la siguiente:

1. `Tweak/UI/Notice.mm` — avisos propios.
2. `Tweak/Features/Downloads/` — popups de descarga y mini reproductor.
3. `Tweak/Features/Navigation/GlassSheets.mm` — hojas.
4. Los menús que abre el tweak.
5. `Tweak/Settings/` — `UIAlertController` y pickers de los ajustes.

## Los cinco casos que hay que provocar en cada una

Son los que rompen, y hay que verlos, no suponerlos:

1. El **último renglón** de una lista larga (ajustes con muchas filas, cola de descargas).
2. El **extremo derecho** de la barra, con el icono más pegado al borde.
3. Dentro de un **panel que scrollea**, abrir un menú.
4. Un **diálogo con su contenido más largo** (texto de aviso o de error largo).
5. **Rotar el teléfono** con el overlay abierto, y abrirlo ya rotado.

Y una sexta comprobación de paridad, que viene del criterio del documento: el mismo
control del sistema **con** el tweak y **sin** el tweak, con el mismo contenido detrás,
en tres fondos —claro, con miniatura de vídeo y oscuro—. Se rechaza si el borde del
vidrio se ve **dos veces**.

## Qué NO se toca

- **No** se implementa muestreo de tinta ni histéresis. En iOS 26 lo resuelve
  `UIGlassEffect` y forzarlo pelea con el sistema (`GLASS_UI_AUDIT.md`, punto 2). Si
  alguien cree que hace falta, primero lo demuestra con una captura del fallo.
- **No** se refactoriza `GlassChrome.mm` ni se mueven ficheros: esta tarea no
  reorganiza, arregla.
- **No** se añaden dependencias.
- **No** se abre nada contra el repo original: este trabajo vive solo en el fork
  (decisión del usuario, 2026-12-02).

## Cómo se comprueba

```
python3 -m unittest discover -s Tests -v      # lo que corre el workflow Deb
make package THEOS_PACKAGE_SCHEME=rootless    # con THEOS en el PATH
```

El push a `main` dispara el workflow **Deb** (`.github/workflows/build-deb.yml`), que
compila rootless y roothide. Un verde ahí prueba que compila; **no** prueba que se vea
bien: eso son capturas en el teléfono.

## Qué hay que entregar

1. Una tabla en `docs/GLASS_UI_AUDIT.md`, sección nueva «Resultados», con **una fila
   por superficie y caso**: qué se vio, qué se cambió, `fichero:línea`, y captura.
2. Las capturas en `screenshots/audit/`, nombradas `<superficie>-<caso>-antes.png` y
   `…-despues.png`.
3. Los cambios en una rama `fix/overlays-<superficie>`, no en `main`, para poder
   revisarlos por separado.
4. Si un caso no se reproduce: la fila va con «no aplica» y **la captura que lo
   demuestra**. Un «no aplica» sin captura no vale.

## Cuándo se puede dar por cerrada

Cuando las cinco superficies tengan sus cinco casos en la tabla, con captura las que
se arreglaron y con captura las que no aplican, el build en verde y la paridad
comprobada en los tres fondos. Si algo queda fuera, se dice en la tabla con el motivo:
la tarea se cierra por evidencia, no por tiempo.
