import json
import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
TWEAK = ROOT / "Tweak"


def read(path):
    return path.read_text(encoding="utf-8", errors="ignore")


def strip_comments(source):
    out = []
    index = 0
    length = len(source)
    state = "code"
    while index < length:
        char = source[index]
        if state == "code":
            if char == "/" and index + 1 < length and source[index + 1] == "/":
                state = "line"
                index += 2
                continue
            if char == "/" and index + 1 < length and source[index + 1] == "*":
                state = "block"
                index += 2
                continue
            out.append(char)
            if char == '"':
                state = "string"
            index += 1
        elif state == "line":
            if char == "\n":
                state = "code"
                out.append(char)
            index += 1
        elif state == "block":
            if char == "*" and index + 1 < length and source[index + 1] == "/":
                state = "code"
                index += 2
                continue
            if char == "\n":
                out.append(char)
            index += 1
        else:
            out.append(char)
            if char == "\\" and index + 1 < length:
                out.append(source[index + 1])
                index += 2
                continue
            if char == '"':
                state = "code"
            index += 1
    return "".join(out)


def parse_arguments(source, start):
    depth = 0
    index = start
    args = []
    current = []
    state = None
    while index < len(source):
        char = source[index]
        if state:
            current.append(char)
            if char == "\\" and index + 1 < len(source):
                current.append(source[index + 1])
                index += 2
                continue
            if char == state:
                state = None
            index += 1
            continue
        if char in ('"', "'"):
            state = char
            current.append(char)
            index += 1
            continue
        if char == "(":
            depth += 1
            current.append(char)
            index += 1
            continue
        if char == ")":
            if depth == 0:
                args.append("".join(current).strip())
                return args, index + 1
            depth -= 1
            current.append(char)
            index += 1
            continue
        if char == "," and depth == 0:
            args.append("".join(current).strip())
            current = []
            index += 1
            continue
        current.append(char)
        index += 1
    return args, index


def literal_string(expression):
    expression = expression.strip()
    pieces = re.findall(r'@?"((?:\\.|[^"\\])*)"', expression)
    remainder = re.sub(r'@?"(?:\\.|[^"\\])*"', "", expression)
    if remainder.strip():
        return None
    return "".join(pieces)


_STRIPPED_SOURCES = None


def stripped_sources():
    global _STRIPPED_SOURCES
    if _STRIPPED_SOURCES is None:
        _STRIPPED_SOURCES = {}
        for path in sorted(TWEAK.rglob("*")):
            if path.suffix in (".m", ".mm", ".h"):
                _STRIPPED_SOURCES[path] = strip_comments(read(path))
    return _STRIPPED_SOURCES


def function_block(source, name):
    match = re.search(r"\b" + re.escape(name) + r"\s*\([^;{}]*\)\s*\{", source)
    if match is None:
        raise AssertionError(f"function {name} not found")
    start = match.end() - 1
    depth = 0
    index = start
    state = None
    while index < len(source):
        char = source[index]
        if state:
            if char == "\\" and index + 1 < len(source):
                index += 2
                continue
            if char == state:
                state = None
            index += 1
            continue
        if char in ('"', "'"):
            state = char
            index += 1
            continue
        if char == "{":
            depth += 1
        elif char == "}":
            depth -= 1
            if depth == 0:
                return source[start : index + 1]
        index += 1
    raise AssertionError(f"function {name} has no closing brace")


class StaticAuditTests(unittest.TestCase):
    def test_no_duplicate_literal_hook_installs(self):
        seen = {}
        duplicates = []
        for path, source in stripped_sources().items():
            if path.suffix not in (".m", ".mm"):
                continue
            for match in re.finditer(r"YTKACEInstall(Instance|Class)Hook\s*\(", source):
                args, _ = parse_arguments(source, match.end())
                if len(args) < 3:
                    continue
                class_name = literal_string(args[0])
                selector_name = literal_string(args[1])
                if class_name is None or selector_name is None:
                    continue
                kind = "+" if match.group(1) == "Class" else "-"
                key = (class_name, kind, selector_name)
                location = f"{path.relative_to(ROOT)}:{source.count(chr(10), 0, match.start()) + 1}"
                if key in seen:
                    duplicates.append(f"{key} at {seen[key]} and {location}")
                else:
                    seen[key] = location
        self.assertEqual(duplicates, [])
        self.assertGreater(len(seen), 500)

    def test_duplicate_hook_registry_logs_and_returns_no(self):
        source = read(TWEAK / "Runtime" / "Hooking.mm")
        block = function_block(source, "YTKACEInstallHook")
        duplicate = re.search(
            r"containsObject:key\]\s*\)\s*\{(.*?)\}", block, re.S
        )
        self.assertIsNotNone(duplicate)
        self.assertIn("YTKACEDownloadLog", duplicate.group(1))
        self.assertIn("return NO;", duplicate.group(1))
        self.assertNotIn("return YES;", duplicate.group(1))

    def test_glass_tags_have_one_source_of_truth(self):
        recipe = TWEAK / "UI" / "GlassRecipe.mm"
        tags = [
            "0x59474C53",
            "0x594D4154",
            "0x59544B",
            "0x59544E",
            "0x594E5343",
        ]
        for tag in tags:
            pattern = re.compile(r"(?<![0-9A-Fa-f])" + tag + r"(?![0-9A-Fa-f])")
            occurrences = []
            for path, source in stripped_sources().items():
                count = len(pattern.findall(source))
                if count:
                    occurrences.extend([path.relative_to(ROOT)] * count)
            with self.subTest(tag=tag):
                self.assertEqual(occurrences, [recipe.relative_to(ROOT)])

    def test_glass_recipe_styles_and_constants(self):
        header = read(TWEAK / "UI" / "GlassRecipe.h")
        source = read(TWEAK / "UI" / "GlassRecipe.mm")
        for name, value in (
            ("YTKACEGlassStyleFrost", 0),
            ("YTKACEGlassStyleClear", 1),
            ("YTKACEGlassStyleDark", 2),
            ("YTKACEGlassStyleCustom", 3),
        ):
            self.assertRegex(header, rf"{name}\s*=\s*{value}\b")
        for name, value in (
            ("YTKACEDarkGlassTintAlpha", r"0\.45"),
            ("YTKACECustomTintStrength", r"0\.30"),
            ("YTKACEDarkGlassBackgroundAlpha", r"0\.34"),
            ("YTKACEPopoverDarkOverlayAlpha", r"0\.34"),
        ):
            self.assertRegex(source, rf"{name}\s*=\s*{value}\s*;")
        for helper in (
            "YTKACEGlassEffectForStyle",
            "YTKACEGlassMaterialAlphaForStyle",
            "YTKACEPanelMaterialEffect",
            "YTKACEPopoverOverlayAlphaForStyle",
            "YTKACEPanelContrastScrimAlphaForStyle",
            "YTKACEDensePanelContrastScrimAlphaForStyle",
            "YTKACEPanelBackgroundColorForStyle",
        ):
            self.assertIn(helper, header)
            self.assertIn(helper, source)
        plain = strip_comments(source)
        material = function_block(plain, "YTKACEGlassMaterialAlphaForStyle")
        self.assertIn("YTKACEGlassStyleFrost || style == YTKACEGlassStyleCustom", material)
        self.assertNotIn("YTKACEGlassStyleClear", material)
        effect = function_block(plain, "YTKACEGlassEffectForStyle")
        self.assertIn("style == YTKACEGlassStyleClear ? 1 : 0", effect)
        dense = function_block(plain, "YTKACEDensePanelContrastScrimAlphaForStyle")
        self.assertIn("YTKACEGlassStyleClear) return 0.22;", dense)

    def test_dead_code_symbols_are_gone(self):
        dead = (
            "YTKACEMasterEnabled",
            "YTKACEMasterEnabledKey",
            "masterChanged",
            "YTKACESystemSheetEffect",
            "YTKACEFindSystemGlassIn",
            "YTKACECaptureSystemSheetGlass",
            "YTKACEGlassWantsMaterial",
            "YTKACESheetGlassEffect",
            "YTKACE.Preference.Enabled",
        )
        for path, source in stripped_sources().items():
            for symbol in dead:
                with self.subTest(path=path.relative_to(ROOT), symbol=symbol):
                    self.assertNotIn(symbol, source)

    def test_glass_sheets_are_split_and_built(self):
        makefile = read(ROOT / "Makefile")
        sources = [
            "Tweak/UI/GlassRecipe.mm",
            "Tweak/Features/Navigation/GlassSheets.mm",
            "Tweak/Features/Navigation/GlassSheetsNative.mm",
            "Tweak/Features/Navigation/GlassSheetsMenus.mm",
            "Tweak/Features/Navigation/GlassSheetsRowSheet.mm",
        ]
        for relative in sources:
            with self.subTest(source=relative):
                self.assertTrue((ROOT / relative).is_file())
                self.assertIn(relative, makefile)
        header = ROOT / "Tweak" / "Features" / "Navigation" / "GlassSheetsInternal.h"
        self.assertTrue(header.is_file())
        self.assertIn(
            "YTKACEInstallGlassSheets",
            read(ROOT / "Tweak" / "Features" / "Navigation" / "GlassSheetsNative.mm"),
        )
        self.assertIn(
            "YTKACEInstallNativeMenus",
            read(ROOT / "Tweak" / "Features" / "Navigation" / "GlassSheetsRowSheet.mm"),
        )

    def test_crash_log_privacy_defaults(self):
        source = read(TWEAK / "Features" / "Downloads" / "DownloadLog.mm")
        self.assertNotIn("0644", source)
        for name in ("YTKACEPrepareCrashLogFile", "YTKACECrashLogText", "YTKACESignalHandler"):
            block = function_block(source, name)
            with self.subTest(function=name):
                self.assertIn("0600", block)
                self.assertIn("O_APPEND", block)
                self.assertIn("fchmod(fd, 0600)", block)

        remove_block = function_block(source, "YTKACERemoveCrashLogFile")
        self.assertIn("removeItemAtURL", remove_block)

        setter_block = function_block(source, "YTKACESetDebugLogsEnabled")
        self.assertIn("YTKACEInstallCrashLogHandler", setter_block)
        self.assertIn("YTKACERemoveCrashLogFile", setter_block)

        install_block = function_block(source, "YTKACEInstallCrashLogHandler")
        self.assertIn("if (!YTKACEDebugLogsEnabled())", install_block)
        self.assertIn("YTKACERemoveCrashLogFile()", install_block)
        self.assertIn("YTKACEExcludeLogFromBackup(crashURL)", install_block)
        self.assertIn("NSGetUncaughtExceptionHandler", install_block)
        self.assertIn("sigaction(YTKACECrashSignals[i], &action, &YTKACEPreviousSignalActions[i])", install_block)

        exception_block = function_block(source, "YTKACEExceptionHandler")
        self.assertIn("YTKACECrashCaptureEnabled", exception_block)
        self.assertIn("YTKACEPreviousExceptionHandler", exception_block)
        signal_block = function_block(source, "YTKACESignalHandler")
        self.assertIn("YTKACECrashCaptureEnabled", signal_block)
        self.assertIn("YTKACEPreviousSignalActions", signal_block)

    def test_docs_publish_glass_matrix_and_privacy(self):
        matrix = read(ROOT / "docs" / "GLASS_MATRIX.md")
        for heading in ("Frost", "Clear", "Dark", "Custom", "Superficie por estilo"):
            self.assertIn(heading, matrix)
        for source in (
            "Tweak/UI/GlassRecipe.mm",
            "Tweak/Features/Navigation/GlassSheetsNative.mm",
            "Tweak/Features/Navigation/GlassSheetsMenus.mm",
            "Tweak/Features/Navigation/GlassSheetsRowSheet.mm",
        ):
            self.assertIn(source, matrix)
        privacy = read(ROOT / "docs" / "PRIVACY.md")
        for phrase in ("Debug logs", "0600", "crash.log", "copias de seguridad"):
            self.assertIn(phrase, privacy)
        index = read(ROOT / "docs" / "README.md")
        self.assertIn("GLASS_MATRIX.md", index)
        self.assertIn("PRIVACY.md", index)
        self.assertIn("docs/PRIVACY.md", read(ROOT / "README.md"))

    def test_whats_new_labels_fork_and_groups_topics(self):
        source = read(TWEAK / "Features" / "Onboarding" / "WhatsNew.mm")
        self.assertIn('@"(Fork @PONCE54958)"', source)
        self.assertIn("YTKACEWNTopicForText", source)
        self.assertIn("YTKACEWNTitleForTopic", source)
        for key in ('@"Interface"', '@"Playback"', '@"Downloads"', '@"General"'):
            self.assertIn(key, source)
        template = read(ROOT / "RELEASE_NOTES.es.md")
        self.assertIn("\n---\n", template)
        self.assertNotIn("- Tweak:", template)

    def test_whats_new_follows_glass_style_and_stays_legible(self):
        source = read(TWEAK / "Features" / "Onboarding" / "WhatsNew.mm")
        self.assertIn("YTKACEApplyGlassBackgroundAlways(sheet, YES)", source)
        self.assertNotIn("YTKACEApplyGlassBackground(sheet, YES)", source)
        self.assertIn("YTKACEDensePanelContrastScrimAlphaForStyle", source)
        self.assertIn("YTKACEContrastScrimTag", source)
        self.assertNotIn("colorWithWhite:0.045 alpha:0.82", source)
        self.assertIn("? 0.42", source)
        recipe = read(TWEAK / "UI" / "GlassRecipe.mm")
        self.assertIn("YTKACEDensePanelContrastScrimAlphaForStyle", recipe)
        notice = read(TWEAK / "UI" / "Notice.mm")
        self.assertIn("YTKACEPanelContrastScrimAlphaForStyle", notice)

    def test_settings_offer_fork_github_and_reopen_whats_new(self):
        root = read(TWEAK / "Settings" / "YTKACERootOptionsController.mm")
        native = read(TWEAK / "Settings" / "NativeSettingsEntry.mm")
        whats_new = read(TWEAK / "Features" / "Onboarding" / "WhatsNew.mm")
        header = read(TWEAK / "YTKACE.h")
        for source in (root, native):
            self.assertIn("PONCE54958", source)
            self.assertIn("https://github.com/PONCE54958/ytkace", source)
            self.assertIn('@"What\'s New"', source)
            self.assertIn("YTKACEShowWhatsNew", source)
        self.assertIn('YTKACELocalized(@"PONCE54958")', root)
        self.assertIn('YTKACELocalized(@"GitHub")', root)
        self.assertIn("void YTKACEShowWhatsNew(void);", header)
        self.assertIn("void YTKACEShowWhatsNew(void) {", whats_new)
        self.assertIn("YTKACEWhatsNewManualRunning", whats_new)
        self.assertIn('YTKACEDebugLog(@"whatsnew", @"manual open', whats_new)
        english = read(ROOT / "Resources" / "YTKACE.bundle" / "en.lproj" / "Localizable.strings")
        for key in ('"GitHub"', '"PONCE54958"', '"What\'s New"'):
            self.assertIn(key, english)

    def test_release_workflow_has_no_overwrite_path(self):
        self.assertFalse((ROOT / ".github" / "workflows" / "publish-ipa.yml").exists())
        workflow = read(ROOT / ".github" / "workflows" / "build-ipa.yml")
        self.assertNotIn("--clobber", workflow)
        self.assertNotIn("release_tag", workflow)
        self.assertIn("grep -v '^- Update SideStore source after IPA build$'", workflow)
        self.assertIn("RELEASE_NOTES.es.md", workflow)
        self.assertTrue((ROOT / "RELEASE_NOTES.es.md").is_file())
        source = json.loads(read(ROOT / "altstore-source.json"))
        self.assertEqual(
            source["apps"][0]["versions"][0]["downloadURL"],
            "https://github.com/PONCE54958/ytkace/releases/latest/download/YTKACE.ipa",
        )


if __name__ == "__main__":
    unittest.main()
