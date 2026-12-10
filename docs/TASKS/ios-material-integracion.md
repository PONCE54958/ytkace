# Tarea: meter el material de iOS en el flujo del repo

**Para quien la coja:** un bot con acceso a este repo y al navegador. Dueño libre; es
trabajo de proceso y documentación, no de pintar UI. Escrita el 2026-12-10.

**Nace de:** `docs/IOS_MATERIAL.md`, que es el barrido de 2692 fichas del archivo de
bookmarks y trae las licencias comprobadas. Ese documento dice **qué** sirve; este dice
**qué hacer con ello**, en orden, con criterio de cierre. Si algo de aquí choca con
`IOS_MATERIAL.md`, manda `IOS_MATERIAL.md`: es el que tiene la evidencia.

**Estado:** nada hecho. Son cuatro piezas independientes: se pueden hacer por separado
y ninguna bloquea a las otras.

---

## 1. La skill de Logos (la que más vale)

`PoomSmart/ios-logos-tweak` — MIT, 112★. Prácticas de escribir tweaks de iOS con Logos.

**Qué hacer**

1. Traer la skill a `docs/vendor/ios-logos-tweak/` (solo su `SKILL.md` y sus
   referencias; **no** su historial ni su `.git`), con su `LICENSE` al lado y una línea
   en `docs/ASSET_PROVENANCE.md` con repo, licencia, fecha y qué se copió.
2. Añadir en `docs/CLEAN_ROOM.md` una nota de una línea: es material de **práctica de
   escritura**, no código que se enlaza; no viaja al `.deb`.
3. Leerla y sacar de ella **cinco reglas concretas** aplicables a `Tweak/Features/**`,
   escritas abajo en este fichero, sección «Reglas sacadas de la skill». No parafrasear
   el documento entero: cinco reglas que cambien cómo se escribe un hook aquí.
4. Comprobar que no contradice lo que el repo ya hace. Si contradice algo, **no se
   cambia el código por la skill**: se apunta la discrepancia y se decide aparte.

**Cómo se cierra:** el `SKILL.md` está en el repo con su licencia y su procedencia, y
hay cinco reglas escritas que un revisor puede aplicar a `Tweak/Features/Navigation/GlassChrome.mm`
sin abrir la skill.

---

## 2. La IPA base: dejar de depender de un enlace

Hoy `README.md` (sección Build) pide «un enlace directo a una IPA desencriptada que
tengas derecho a usar». Es el único bloqueo externo del build.

**Qué hacer**

1. Documentar en `README.md`, bajo Build, el camino completo con las dos herramientas
   que están verificadas y son MIT: `majd/ipatool` (12.651★) para obtener la app y
   `DrWhax/unfairplay` (1.348★) para desencriptarla en Mac con Apple Silicon.
2. Decir en el texto, sin adornos, lo que cada una **no** hace: `ipatool` descarga pero
   no desencripta; `unfairplay` desencripta lo que ya tienes. Y que la responsabilidad
   de tener derecho a usar esa IPA es de quien la usa, que es lo que ya dice el README.
3. **No** añadir ninguna de las dos como dependencia del workflow de Actions: son
   locales, con cuenta de Apple y Mac. El workflow sigue pidiendo el enlace.

**Cómo se cierra:** una persona que nunca lo ha hecho puede seguir el README y llegar
a una IPA inyectable, sin preguntar. Sin capturas de por medio: son comandos.

---

## 3. Auditar el build antes de repartirlo

`Kianuni/WQGuard` — MIT, 154★, Swift. Auditoría de solo lectura: escape de sandbox,
revisión de IPA, CVE de firmware.

**Qué hacer**

1. Correrlo sobre **un** build nuestro y guardar el resultado en
   `docs/audit/wqguard-<fecha>.txt`, con la versión del tweak y la del IPA base.
2. Si encuentra algo que el tweak provoca, **se abre una tarea aparte** con el hallazgo.
   Esta tarea no arregla nada: mide y deja constancia.
3. Si no encuentra nada, la línea va igual: «sin hallazgos» es un resultado, y su
   ausencia es lo que hace pensar que no se corrió.

**Cómo se cierra:** hay un fichero de resultado por build auditado, con fecha y
versiones, y los hallazgos están en tareas propias.

---

## 4. Opcional: la caída a material en iOS 17+

`muhittincamdali/LiquidGlassKit` — MIT, 30★, Swift. Vidrio en SwiftUI con caída a
material cuando el sistema no lo tiene.

**No hacerlo todavía.** Este repo es Objective-C y no tiene puente a Swift; enlazarlo
obliga a añadir Swift a la compilación. Lo que se toma es **la técnica**: cómo degrada a
material y con qué criterio elige una cosa u otra. Si alguien quiere el código, primero
la tarea dice qué se gana, cuánto pesa en la compilación y cómo se comprueba.

**Cómo se cierra (si se hace):** una nota en `docs/GLASS_UI_AUDIT.md` con la técnica y
su criterio, sin código nuevo en el tweak.

---

## Lo que NO se toca en esta tarea

- **Nada de código de tweak ajeno.** `BHInstagram` no tiene licencia,
  `gunshot` tiene una propia sin leer, `ImmortalizerJailed` y `PassThemer` son GPL-3.0.
  Ver el porqué en `docs/IOS_MATERIAL.md`, sección 2.
- **Ningún cambio en `main` directamente:** rama `docs/ios-material` (o
  `chore/ios-material`) y se revisa antes de mergear.
- **Nada contra el repo original**: este trabajo vive solo en el fork.

## Reglas sacadas de la skill

_(vacío: las escribe quien haga el punto 1, y aquí se quedan para que se puedan citar)_

## Evidencia que se espera al final

| Pieza | Qué deja |
|---|---|
| 1. Skill de Logos | `docs/vendor/ios-logos-tweak/` + 5 reglas arriba + línea en `ASSET_PROVENANCE.md` |
| 2. IPA base | sección Build del `README.md` reescrita |
| 3. Auditoría | `docs/audit/wqguard-<fecha>.txt` |
| 4. Opcional | nota en `GLASS_UI_AUDIT.md`, solo si se decide hacer |
