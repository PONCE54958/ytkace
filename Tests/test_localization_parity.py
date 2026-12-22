import pathlib
import re
import unittest


ROOT = pathlib.Path(__file__).resolve().parents[1]
BUNDLE = ROOT / "Resources" / "YTKACE.bundle"
PAIR = re.compile(r'"((?:\\.|[^"\\])*)"\s*=\s*"((?:\\.|[^"\\])*)"\s*;', re.S)
LITERAL_CALL = re.compile(r'YTKACELocalized\(\s*@"((?:\\.|[^"\\])*)"\s*\)')


def unescape(value):
    out = []
    index = 0
    while index < len(value):
        char = value[index]
        if char == "\\" and index + 1 < len(value):
            escape = value[index + 1]
            if escape == "U" and index + 5 < len(value):
                try:
                    out.append(chr(int(value[index + 2:index + 6], 16)))
                    index += 6
                    continue
                except ValueError:
                    pass
            out.append({"n": "\n", "t": "\t", "r": "\r", '"': '"', "\\": "\\", "'": "'"}.get(escape, escape))
            index += 2
            continue
        out.append(char)
        index += 1
    return "".join(out)


def load_strings(path):
    strings = {}
    for match in PAIR.finditer(path.read_text(encoding="utf-8")):
        strings[unescape(match.group(1))] = unescape(match.group(2))
    return strings


class LocalizationParityTests(unittest.TestCase):
    def test_all_locales_have_the_same_keys(self):
        english = load_strings(BUNDLE / "en.lproj" / "Localizable.strings")
        self.assertGreater(len(english), 1000)
        for directory in sorted(BUNDLE.glob("*.lproj")):
            with self.subTest(locale=directory.name):
                strings = load_strings(directory / "Localizable.strings")
                missing = sorted(set(english) - set(strings))
                extra = sorted(set(strings) - set(english))
                self.assertEqual(missing, [], f"{directory.name} is missing keys")
                self.assertEqual(extra, [], f"{directory.name} has extra keys")

    def test_literal_localized_keys_exist_in_english(self):
        english = load_strings(BUNDLE / "en.lproj" / "Localizable.strings")
        missing = set()
        for path in sorted((ROOT / "Tweak").rglob("*")):
            if path.suffix not in (".m", ".mm", ".h"):
                continue
            source = path.read_text(encoding="utf-8", errors="ignore")
            for match in LITERAL_CALL.finditer(source):
                key = unescape(match.group(1))
                if key not in english:
                    missing.add(key)
        self.assertEqual(sorted(missing), [])

    def test_available_languages_match_bundles(self):
        source = (ROOT / "Tweak" / "Runtime" / "Localization.mm").read_text(encoding="utf-8")
        match = re.search(r"YTKACEAvailableLanguages\(void\)\s*\{.*?return @\[(.*?)\];", source, re.S)
        self.assertIsNotNone(match)
        languages = {code for code in re.findall(r'@"([^"]+)"', match.group(1)) if code != "system"}
        bundles = {directory.name[:-6] for directory in BUNDLE.glob("*.lproj")}
        self.assertEqual(languages, bundles)


if __name__ == "__main__":
    unittest.main()
