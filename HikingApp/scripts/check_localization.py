#!/usr/bin/env python3
"""Run from any directory on macOS. Check app and extension translations."""
import json
from pathlib import Path
import re
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "HikingAppClient"
RESOURCES = APP / "App/Resources"
LANGUAGES = ("en", "zh-Hans")
FAILURES = []
PLACEHOLDER = re.compile(r"\{\d+\}|%(?:\d+\$)?(?:\.\d+)?(?:ld|lld|d|f|@)")
LITERAL = re.compile(r'\bL10n\.(ui|text|tr|format)\(\s*("(?:[^"\\]|\\[nrt"\\])*")')
STATIC_UI = re.compile(
    r'\b(?:Text|Label|Button|Toggle|Picker|TextField|SecureField|navigationTitle|alert|'
    r'accessibilityLabel|accessibilityHint|confirmationDialog|Section|LabeledContent|'
    r'ContentUnavailableView|ProgressView|NavigationLink|Tab)\(\s*"[^"\n]*[一-鿿]'
)


def check(path, table):
    for key, translations in table.items():
        label = f"{path.name}: {key}"
        if not all(translations.get(lang, "").strip() for lang in LANGUAGES):
            FAILURES.append(f"{label}: missing translation")
            continue
        english, chinese = (translations[lang] for lang in LANGUAGES)
        if sorted(PLACEHOLDER.findall(english)) != sorted(PLACEHOLDER.findall(chinese)):
            FAILURES.append(f"{label}: mismatched placeholders")
        if re.search("[一-鿿]", english):
            FAILURES.append(f"{label}: Chinese text in English translation")
    print(f"{path.relative_to(ROOT)} — {len(table)} keys")


def strings(folder, name):
    table = {}
    for lang in LANGUAGES:
        path = folder / f"{lang}.lproj" / f"{name}.strings"
        result = subprocess.check_output(["plutil", "-convert", "json", "-o", "-", str(path)])
        values = json.loads(result)
        if len(values) != len(re.findall(r'^\s*"(?:[^"\\]|\\.)+"\s*=', path.read_text(), re.M)):
            FAILURES.append(f"{path}: duplicate or malformed key")
        for key, value in values.items():
            table.setdefault(key, {})[lang] = value
    check(path, table)
    return table


def catalog(path):
    result = {}
    for key, item in json.loads(path.read_text())["strings"].items():
        result[key] = {}
        for lang, unit in item.get("localizations", {}).items():
            string = unit.get("stringUnit", {})
            if string.get("state") == "translated":
                result[key][lang] = string["value"]
    check(path, result)
    return result


def main():
    default = strings(RESOURCES, "Localizable")
    strings(RESOURCES, "InfoPlist")
    camera = strings(RESOURCES, "SecondCamera")
    strings(ROOT / "HikingLockCamera", "InfoPlist")
    interface = catalog(RESOURCES / "Interface.xcstrings")
    for folder in ("HikingLiveWidget", "HikingLockCamera"):
        extension = catalog(ROOT / folder / "Localizable.xcstrings")
        for path in (ROOT / folder).rglob("*.swift"):
            for key in re.findall(r'String\(localized: "([^"]+)"\)', path.read_text()):
                if key not in extension:
                    FAILURES.append(f"{path}: missing {key}")
    for path in APP.rglob("*.swift"):
        source = path.read_text()
        for method, literal in LITERAL.findall(source):
            key = json.loads(literal)
            if key not in (interface if method == "ui" else default):
                FAILURES.append(f"{path.name}: missing {key}")
        for key in re.findall(r'\btr\(\s*"(second_camera\.[^"]+)"', source):
            if key not in camera:
                FAILURES.append(f"{path.name}: missing {key}")
        for i, line in enumerate(source.splitlines(), start=1):
            if not line.lstrip().startswith("//") and STATIC_UI.search(line):
                FAILURES.append(f"{path.name}:{i}: untranslated UI literal")
    if FAILURES:
        sys.exit("\n".join(FAILURES))


if __name__ == "__main__":
    main()
