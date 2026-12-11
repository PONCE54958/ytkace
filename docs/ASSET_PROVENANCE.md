# Asset provenance

## Bundled visual assets

- `sponsorblock_shield_template@3x.png` — original YTKACE project artwork supplied by the project owner.

All other settings and interface icons are requested from SF Symbols at runtime and are not redistributed as image files.

## Vendored development material

- `docs/GLASS_MOTION_RULES.md` — valores de movimiento citados de `Duoasa/Liquid-Glass-Design-Spec` (MIT), leídos el 2026-12-11 de su `tokens.json`. **No se copió ningún fichero**: se citan cifras (90 ms y escala 0,985 al pulsar, 140 ms al pasar el ratón) y la traducción a UIKit es de este repo.
- `docs/vendor/ios-logos-tweak/` — `PoomSmart/ios-logos-tweak`, MIT, commit `c19b9c9`, copied 2026-12-10. Contains `SKILL.md`, `reference.md` and `LICENSE` only (no git history). It is writing guidance for hooks; it is not compiled and does not ship in the `.deb` or the IPA.

## Project resources

The localization files and bundle metadata are maintained as part of YTKACE. YouTube artwork, logos and thumbnails displayed by features are loaded from YouTube or from the user's own downloaded media and are not shipped in this repository.
