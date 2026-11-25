#!/usr/bin/env bash
# Refreshes Resources/Localizable.xcstrings from the String(localized:defaultValue:) calls in the sources, the way
# Xcode does: the compiler emits .stringsdata, xcstringstool merges them. New keys appear with only their English
# defaultValue; add the text for every other language in the catalog (any editor, or Xcode). Missing translations,
# translations to review after an English change, and keys no longer in the code are printed. docs/TECH_SPEC.md §1.
set -euo pipefail
cd "$(dirname "$0")/.."
# The compiler writes a file's .stringsdata only when it compiles that file, so an incremental build alone would
# leave out every unchanged file (and sync would mark its keys stale). Keep the .stringsdata next to their own
# build directory between runs; without them, build that directory from scratch.
STRINGS=build/strings
SCRATCH=build/strings-build
if [[ ! -d "$STRINGS" ]]; then rm -rf "$SCRATCH"; fi
mkdir -p "$STRINGS"
swift build --scratch-path "$SCRATCH" -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path \
    -Xswiftc "$PWD/$STRINGS" > /dev/null
# Drop the strings of source files that no longer exist.
python3 - "$STRINGS" <<'PY'
import glob, json, os, sys
for f in glob.glob(os.path.join(sys.argv[1], "*.stringsdata")):
    if not os.path.exists(json.load(open(f)).get("source", "")): os.remove(f)
PY
xcrun xcstringstool sync Resources/Localizable.xcstrings --stringsdata "$STRINGS"/*.stringsdata
python3 - <<'PY'
import json
# Must match LANGUAGES in Scripts/bundle.sh. English is the source language: its text is the defaultValue in the
# code (String(localized: "area.name", defaultValue: "English")), so only the other languages are listed.
langs = ["vi", "zh-Hans", "zh-Hant", "ja", "ko", "fr", "de", "es", "pt-BR", "ru", "it"]
path = "Resources/Localizable.xcstrings"
d = json.load(open(path))
assert d["sourceLanguage"] == "en", "the catalog's source language must be English"
# xcstringstool sync neither updates the English text nor flags translations when a defaultValue changes in the
# code: do both here, so the catalog's English always matches the code.
import glob
code = {}
for f in glob.glob("build/strings/*.stringsdata"):
    for entry in json.load(open(f)).get("tables", {}).get("Localizable", []):
        key, value = entry["key"], entry.get("value", entry["key"])
        if code.setdefault(key, value) != value:
            raise SystemExit(f"error: key {key} has two default values: {code[key]!r} and {value!r}")
changed = False
for key, value in code.items():
    entry = d["strings"].get(key)
    if not key or entry is None: continue
    locs = entry.setdefault("localizations", {})
    en = locs.get("en", {}).get("stringUnit", {}).get("value")
    if en == value: continue
    if en is not None:
        print(f"    English changed: {key}: {en!r} -> {value!r}")
        for lang, unit in locs.items():
            if lang != "en" and "stringUnit" in unit: unit["stringUnit"]["state"] = "needs_review"
    locs["en"] = {"stringUnit": {"state": "translated", "value": value}}
    changed = True
if changed:
    json.dump(d, open(path, "w"), ensure_ascii=False, indent=2, sort_keys=True)
keys = [k for k in d["strings"] if k]
print(f"{len(keys)} strings")
for lang in langs:
    todo = [k for k in keys if lang not in d["strings"][k].get("localizations", {})]
    print(f"  {lang}: {len(todo)} missing")
    for k in todo: print(f"    missing {lang}:", k)
# Translations left from before an English change, to check and then set back to "translated".
review = [(k, l) for k, v in d["strings"].items() for l, u in v.get("localizations", {}).items()
          if u.get("stringUnit", {}).get("state") == "needs_review"]
for k, l in review: print(f"    needs review {l}:", k)
stale = [k for k, v in d["strings"].items() if v.get("extractionState") == "stale"]
for k in stale: print("    stale (no longer in the code):", k)
PY
