# Material del archivo de bookmarks que sirve a YTKACE

Barrido de las **2692 fichas** del archivo (no solo la corrida del 9 de dic), buscando
lo que encaja en un tweak de iOS en Objective-C/Objective-C++. Licencias comprobadas
con la API de GitHub el 2026-12-09.

Regla de este documento: **un repo sin licencia no se copia**. En GitHub, sin licencia
significa todos los derechos reservados, por muchos archivos que tenga.

---

## 1. Lo que sí entra, y para qué

### `PoomSmart/ios-logos-tweak` — MIT, 112★

**Lo más valioso del barrido.** Es una **skill de agente** con las prácticas de escribir
tweaks de iOS con Logos, del mismo autor que lleva años publicando tweaks. Sirve tal
cual para que un bot escriba hooks correctos en este repo, en vez de deducirlos.

- **Cómo entra:** como skill de desarrollo, no como dependencia del tweak. Se lee y se
  usa al escribir `Tweak/Features/**`.
- **Por qué importa:** este repo son 4.000+ líneas de hooks de `objc_msgSend` y
  asociaciones. Las reglas de Logos (qué hookear, cómo encadenar, cómo no romper el
  `%orig`) son justo donde se cometen los fallos que luego cuestan un bug de YouTube.

### `majd/ipatool` — MIT, 12.651★, Go

CLI para buscar y descargar apps de la App Store. **El flujo de este repo necesita una
IPA de YouTube desencriptada**, y hoy eso se pide «un enlace directo a una IPA que
tengas derecho a usar». Esto automatiza la parte de obtener la app.
- **Cómo entra:** herramienta de desarrollo, fuera del tweak. Nada de esto se compila
  dentro del `.deb`.
- Aviso: descargar una app **no la desencripta**; para eso hace falta el siguiente.

### `DrWhax/unfairplay` — MIT, 1.348★, Go

Desencripta IPAs en Mac con Apple Silicon. Es la pieza que falta entre «tengo la app» y
«tengo una IPA que puedo inyectar», que es lo que pide el workflow de build.
- **Cómo entra:** herramienta local, igual que la anterior.

### `Kianuni/WQGuard` — MIT, 154★, Swift

Auditoría **de solo lectura** para iOS: escape de sandbox, revisión de IPA y CVE de
firmware. Útil para revisar nuestro propio build antes de repartirlo.
- **Cómo entra:** herramienta de auditoría; no se enlaza al tweak.

### `muhittincamdali/LiquidGlassKit` — MIT, 30★, Swift

Superficies de vidrio en SwiftUI con caída a material en iOS 17. No se puede enlazar
desde Objective-C sin un puente, así que **su valor es la técnica**: cómo degrada a
material cuando el sistema no tiene vidrio.

### Reglas sin código, que ya están aplicadas o escritas

- **@CristianRus4**: en vidrio líquido, botón en la barra en vez de título. Ya cumplido
  por el repo (`GlassChrome.mm:682-698`); ver `GLASS_UI_AUDIT.md`.
- **@Kubai087**: el prompt del material de vidrio (color tomado de la escena, no un
  blanco translúcido).
- **`lab.vaunb.lu/blur-distance`**: el desenfoque escala con la distancia —1,33 px con
  una pestaña, 4 px con tres, muelle de 530 ms—. Material de regla, no de código.

---

## 2. Lo que NO se copia, y por qué (para no volver a proponerlo)

| Repo | Licencia | Qué es | Veto |
|---|---|---|---|
| `BandarHL/BHInstagram` (566★) | **sin licencia** | Tweak de Instagram en Objective-C | Sin licencia = todos los derechos reservados. Se lee como referencia de estructura, no se copia una línea. |
| `tqmane/gunshot` (465★) | **propia** (`NOASSERTION`) | Tweak de Google Photos | Hay que leer el texto de la licencia antes de nada; por defecto, no. |
| `sergealagon/ImmortalizerJailed` (116★) | **GPL-3.0** | Versión jailed de Immortalizer | Mismo veto que PineTS: GPL obliga a abrir el repo que lo contenga. |
| `SpyGdev/PassThemer` (6★) | **GPL-3.0** | Temas de pantalla de bloqueo | Igual. |
| Glisse · `onlymoein/liquidglass` · `bilalgursen/liquid-glass` | MIT | Vidrio en **React/WebGL** | Otro lenguaje y otra pila: son web. De liquidglass vale su carpeta `parity/`. |
| `bilalgursen/liquid-glass` «control components» | MIT | Controles de vidrio **para React** | Se lee el efecto; se reescribe en UIKit. |

**El patrón, y conviene tenerlo presente:** los tweaks de iOS del archivo caen casi
todos en dos sacos malos — **GPL** o **sin licencia**. Por eso lo que se integra de
esta lista son *herramientas* (MIT) y *técnica*, no código de tweak ajeno.

---

## 3. Qué haría primero, en orden

1. **`ios-logos-tweak`** como skill de desarrollo: toca todo el código futuro del repo
   y cuesta cero enlazarlo.
2. **`ipatool` + `unfairplay`** para que la build no dependa de que alguien encuentre
   una IPA en un enlace: es el único bloqueo externo del workflow.
3. **`WQGuard`** como paso de auditoría antes de publicar un build.
4. `LiquidGlassKit`, solo si algún día se quiere la degradación a material en iOS 17+.

Nada de esto cambia el `.deb` ni añade dependencias al tweak: son herramientas y
prácticas de quien lo escribe.
