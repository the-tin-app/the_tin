#!/usr/bin/env python3
"""Builds ios/TheTin/Resources/card-names.json: card id -> its German, Italian, French, Spanish
and Portuguese name, from TCGdex's public card database (github.com/tcgdex/cards-database, MIT).

The scanner reads it to recognise a card printed in one of those languages, and the app uses it
to tell which language a scanned card is in. Only names that differ from the English one are
kept; es-mx and pt-br fill in when plain es / pt are missing. TCG Pocket (a digital game) and the
Asian data are skipped. Card ids are TCGdex's ("sv01-025"), the same ids the catalog uses.

Standard library only. Pin the commit so a rebuild is reproducible:

    python3 ios/scripts/build_card_names.py --commit <sha>          # downloads that commit
    python3 ios/scripts/build_card_names.py --src <unpacked repo>   # or uses a local copy
"""
import argparse, io, json, os, re, sys, tarfile, urllib.request

LANGS = ["de", "it", "fr", "es", "pt"]
FALLBACK = {"es": ["es-mx"], "pt": ["pt-br", "pt-pt"]}
SKIP_SERIES = {"Pokémon TCG Pocket"}
OUT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "TheTin", "Resources", "card-names.json")

SET_ID = re.compile(r'^\tid:\s*["\']([^"\']+)["\']', re.M)
NAME_BLOCK = re.compile(r'^\tname:\s*\{(.*?)^\t\}', re.M | re.S)
ENTRY = re.compile(r'^\t\t["\']?([a-z]{2}(?:-[a-z]{2})?)["\']?\s*:\s*("(?:[^"\\]|\\.)*"|\'(?:[^\'\\]|\\.)*\')', re.M)


def unquote(lit: str) -> str:
    body = lit[1:-1]
    return re.sub(r'\\(.)', lambda m: {"n": "\n", "t": "\t"}.get(m.group(1), m.group(1)), body)


def names_in(text: str):
    m = NAME_BLOCK.search(text)
    if not m:
        return None
    return {k: unquote(v).strip() for k, v in ENTRY.findall(m.group(1))}


def build(data_dir: str):
    out, cards, skipped = {}, 0, []
    for serie in sorted(os.listdir(data_dir)):
        serie_dir = os.path.join(data_dir, serie)
        if serie in SKIP_SERIES or not os.path.isdir(serie_dir):
            continue
        for set_file in sorted(f for f in os.listdir(serie_dir) if f.endswith(".ts")):
            card_dir = os.path.join(serie_dir, set_file[:-3])
            if not os.path.isdir(card_dir):
                continue
            m = SET_ID.search(open(os.path.join(serie_dir, set_file), encoding="utf-8").read())
            if not m:
                skipped.append(set_file); continue
            set_id = m.group(1)
            for card_file in sorted(f for f in os.listdir(card_dir) if f.endswith(".ts")):
                names = names_in(open(os.path.join(card_dir, card_file), encoding="utf-8").read())
                if not names or not names.get("en"):
                    skipped.append(f"{set_id}/{card_file}"); continue
                cards += 1
                en = names["en"]
                row = {}
                for lang in LANGS:
                    name = names.get(lang) or next((names[f] for f in FALLBACK.get(lang, []) if names.get(f)), None)
                    if name and name != en:
                        row[lang] = name
                if row:
                    out[f"{set_id}-{card_file[:-3]}"] = row
    return out, cards, skipped


def main():
    ap = argparse.ArgumentParser()
    g = ap.add_mutually_exclusive_group(required=True)
    g.add_argument("--commit", help="tcgdex/cards-database commit to download")
    g.add_argument("--src", help="an unpacked copy of the repository")
    ap.add_argument("--out", default=OUT)
    a = ap.parse_args()
    if a.commit:
        url = f"https://codeload.github.com/tcgdex/cards-database/tar.gz/{a.commit}"
        raw = urllib.request.urlopen(url, timeout=120).read()
        tmp = os.path.join(os.path.dirname(a.out), ".tcgdex-tmp")
        with tarfile.open(fileobj=io.BytesIO(raw)) as t:
            members = [m for m in t.getmembers() if m.isfile() and (
                ("/data/" in m.name and m.name.endswith(".ts")) or m.name.count("/") == 1 and m.name.endswith("/LICENSE"))]
            t.extractall(tmp, members=members, filter="data")
        root = os.path.join(tmp, os.listdir(tmp)[0])
        source = a.commit
    else:
        root, source = a.src, os.path.basename(os.path.abspath(a.src))
    names, cards, skipped = build(os.path.join(root, "data"))
    # MIT asks for the notice to travel with "substantial portions", so the licence rides inside
    # the file itself rather than in a sidecar that could be left behind.
    license_text = open(os.path.join(root, "LICENSE"), encoding="utf-8").read().strip()
    doc = {"source": f"TCGdex cards-database {source} (MIT, github.com/tcgdex/cards-database)",
           "license": license_text, "languages": LANGS, "names": names}
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False, separators=(",", ":"), sort_keys=True)
    if a.commit:
        import shutil; shutil.rmtree(tmp, ignore_errors=True)
    per = {l: sum(1 for r in names.values() if l in r) for l in LANGS}
    print(f"cards read {cards}, with a translated name {len(names)}, per language {per}, "
          f"skipped {len(skipped)}, {os.path.getsize(a.out)/1e6:.2f} MB -> {a.out}", file=sys.stderr)
    for s in skipped[:20]:
        print("  skipped", s, file=sys.stderr)


if __name__ == "__main__":
    main()
