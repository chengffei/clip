#!/usr/bin/env python3
"""Builds the six translated pages of the app site from the two hand-written ones.

docs/index.html (English) and docs/zh/index.html (Simplified Chinese) stay the
source: edit them as before. They must keep the same tag structure. This script
pairs their text and attributes, looks up each English string in
scripts/site/i18n/<lang>.json and writes docs/<dir>/index.html for zh-Hant, ja,
ko, de, fr and es. A missing translation stops the build; nothing falls back to
English silently. It also rewrites the language menu, hreflang links and
og:locale tags of all eight pages, and docs/sitemap.xml.

    python3 scripts/site/build.py            # build
    python3 scripts/site/build.py --extract  # write i18n/_source.json: every key, with the zh text for reference
"""
import datetime
import json
import re
import sys
from pathlib import Path

# 语言按钮图标（和 Leaf、Nib 官网一致）
GLOBE_SVG = '<svg class="globe" viewBox="0 0 16 16" aria-hidden="true"><g fill="none" stroke="currentColor" stroke-width="1.2"><circle cx="8" cy="8" r="6.4"/><ellipse cx="8" cy="8" rx="2.8" ry="6.4"/><path d="M1.6 8h12.8M2.6 4.8h10.8M2.6 11.2h10.8"/></g></svg>'
CHEVRON_SVG = '<svg class="chevron" viewBox="0 0 10 10" aria-hidden="true"><path d="M2 3.8l3 3 3-3" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>'

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).parent
DOCS = ROOT / "docs"
APP = "clip"
INFO_PLIST = "Clip/App/Info.plist"
ZH_ONLY_IMAGES = {}  # zh image -> image for the other generated languages (Traditional Chinese keeps the zh one)
SITE = f"https://chengffei.github.io/{APP}/"
VERSION = re.search(r"<key>CFBundleShortVersionString</key>\s*<string>([^<]+)</string>",
                    (ROOT / INFO_PLIST).read_text()).group(1)

# Order = order in the language menu. dir is the folder under docs/ (English at the root).
LANGS = {
    "en":      dict(dir="",         html="en",      og="en_US", name="English"),
    "zh":      dict(dir="zh/",      html="zh-Hans", og="zh_CN", name="简体中文"),
    "zh-Hant": dict(dir="zh-hant/", html="zh-Hant", og="zh_TW", name="繁體中文"),
    "ja":      dict(dir="ja/",      html="ja",      og="ja_JP", name="日本語"),
    "ko":      dict(dir="ko/",      html="ko",      og="ko_KR", name="한국어"),
    "fr":      dict(dir="fr/",      html="fr",      og="fr_FR", name="Français"),
    "de":      dict(dir="de/",      html="de",      og="de_DE", name="Deutsch"),
    "es":      dict(dir="es/",      html="es",      og="es_ES", name="Español"),
}
GENERATED = [l for l in LANGS if l not in ("en", "zh")]

INLINE = {"b", "strong", "em", "i", "code", "kbd", "br", "small", "sup", "sub", "span", "a", "abbr", "time", "mark"}
TEXT_ATTRS = {"content", "alt", "aria-label", "title", "placeholder"}  # plus every data-* attribute

MONTHS = {
    "en": "January February March April May June July August September October November December".split(),
    "fr": "janvier février mars avril mai juin juillet août septembre octobre novembre décembre".split(),
    "de": "Januar Februar März April Mai Juni Juli August September Oktober November Dezember".split(),
    "es": "enero febrero marzo abril mayo junio julio agosto septiembre octubre noviembre diciembre".split(),
}


def local_date(iso, lang):
    d = datetime.date.fromisoformat(iso)
    return {
        "zh-Hant": f"{d.year} 年 {d.month} 月 {d.day} 日",
        "ja": f"{d.year}年{d.month}月{d.day}日",
        "ko": f"{d.year}년 {d.month}월 {d.day}일",
        "fr": f"{d.day} {MONTHS['fr'][d.month - 1]} {d.year}",
        "de": f"{d.day}. {MONTHS['de'][d.month - 1]} {d.year}",
        "es": f"{d.day} de {MONTHS['es'][d.month - 1]} de {d.year}",
    }[lang]


def tokens(s):
    return [t for t in re.split(r"(<[^>]+>)", s) if t]


def tag_name(t):
    m = re.match(r"</?([a-zA-Z0-9]+)", t)
    return m.group(1).lower() if m else ""


def segments(s):
    """Block tags stand alone; text and inline tags between them form one segment."""
    out, cur = [], []
    for t in tokens(s):
        if t.startswith("<") and tag_name(t) not in INLINE:
            if cur:
                out.append("".join(cur))
                cur = []
            out.append(t)
        else:
            cur.append(t)
    if cur:
        out.append("".join(cur))
    return out


def key(s):
    """Lookup key for a text segment: trimmed, with the version and dates neutralised."""
    s = s.strip().replace(VERSION, "{{VERSION}}")
    return re.sub(r'<time datetime="[^"]*">[^<]*</time>', "<time>{{DATE}}</time>", s)


def attrs(tag):
    return re.findall(r'([a-zA-Z_:][-a-zA-Z0-9_:.]*)="([^"]*)"', tag)


MENU = r'<a class="lang-toggle"[^>]*>[^<]*</a>|<details class="langs">.*?</details>|<langmenu>'


def text_attr(tag, name, value):
    """Attributes that carry visible or indexed text; URLs and og:locale are handled by head_links."""
    return ((name in TEXT_ATTRS or name.startswith("data-")) and not value.startswith("http")
            and "og:locale" not in tag)


def pairs():
    """Yield (kind, en, zh) for every pair of segments. The language menu is left out."""
    en, zh = [re.sub(MENU, "<langmenu>", (DOCS / f).read_text(), count=1, flags=re.S) for f in ("index.html", "zh/index.html")]
    a, b = segments(en), segments(zh)
    assert len(a) == len(b), f"en and zh differ in structure: {len(a)} vs {len(b)} segments"
    prev_ld = prev_raw = False
    for x, y in zip(a, b):
        is_tag = x.startswith("<") and tag_name(x) not in INLINE
        if is_tag:
            assert tag_name(x) == tag_name(y), f"tag mismatch: {x[:60]} / {y[:60]}"
        if prev_ld and not is_tag:
            yield "json", x, y
        elif prev_raw and not is_tag:
            yield "raw", x, y
        elif is_tag:
            yield "tag", x, y
        elif x.strip() != y.strip():
            yield "text", x, y
        else:
            yield "same", x, y
        prev_ld = is_tag and 'application/ld+json' in x
        prev_raw = is_tag and not prev_ld and tag_name(x) in ("style", "script") and not x.startswith("</")


def json_pairs(x, y, out):
    if isinstance(x, dict):
        for k in x:
            json_pairs(x[k], y[k], out)
    elif isinstance(x, list):
        for i, j in zip(x, y):
            json_pairs(i, j, out)
    elif isinstance(x, str) and x != y and not x.startswith("http") and len(x) > 2:
        out.append((x, y))


def needed():
    """Every key the translation tables must have, with the Chinese text beside it."""
    keys = {}
    for kind, x, y in pairs():
        if kind == "text":
            keys.setdefault(key(x), key(y))
        elif kind == "tag":
            for (n, v), (_, w) in zip(attrs(x), attrs(y)):
                if v != w and text_attr(x, n, v):
                    keys.setdefault(v.replace(VERSION, "{{VERSION}}"), w.replace(VERSION, "{{VERSION}}"))
        elif kind == "json":
            found = []
            json_pairs(json.loads(x), json.loads(y), found)
            for v, w in found:
                if v not in ("en", "en_US"):
                    keys.setdefault(v.replace(VERSION, "{{VERSION}}"), w.replace(VERSION, "{{VERSION}}"))
    return keys


def translate_json(x, y, table, lang):
    if isinstance(x, dict):
        return {k: (LANGS[lang]["html"] if k == "inLanguage" else translate_json(x[k], y[k], table, lang)) for k in x}
    if isinstance(x, list):
        return [translate_json(i, j, table, lang) for i, j in zip(x, y)]
    if isinstance(x, str) and x != y:
        if x.startswith("http"):
            return y.replace(f"/{APP}/zh/", f"/{APP}/" + LANGS[lang]["dir"])
        if len(x) > 2:
            return table[x.replace(VERSION, "{{VERSION}}")].replace("{{VERSION}}", VERSION)
    return y


def build(lang, table):
    d = LANGS[lang]["dir"]
    out = []
    for kind, x, y in pairs():
        if kind == "same":
            out.append(y)
        elif kind == "raw":
            # Inline CSS and scripts are not translated; CJK pages take the Chinese page's (its font stack).
            out.append(y if lang in ("zh-Hant", "ja", "ko") else x)
        elif kind == "text":
            lead, trail = re.match(r"\s*", y).group(), re.search(r"\s*$", y).group()
            t = table[key(x)].replace("{{VERSION}}", VERSION)
            # The table holds the English tags; use the Chinese page's (relative paths one level down, its anchors).
            for te, tz in zip(re.findall(r"<[^>]+>", x), re.findall(r"<[^>]+>", y)):
                if te != tz and not te.startswith("<time"):
                    t = t.replace(te, tz)
            m = re.search(r'<time datetime="([^"]*)">', y)
            if m:
                t = t.replace("<time>{{DATE}}</time>", f'<time datetime="{m.group(1)}">{local_date(m.group(1), lang)}</time>')
            out.append(lead + t + trail)
        elif kind == "json":
            obj = translate_json(json.loads(x), json.loads(y), table, lang)
            indent = re.match(r"\s*", y).group()
            out.append(indent + json.dumps(obj, ensure_ascii=False, indent=2) + "\n")
        else:
            tag = y
            for (n, v), (_, w) in zip(attrs(x), attrs(y)):
                if v != w and text_attr(x, n, v):
                    t = table[v.replace(VERSION, "{{VERSION}}")].replace("{{VERSION}}", VERSION).replace('"', "&quot;")
                    tag = tag.replace(f'{n}="{w}"', f'{n}="{t}"', 1)
            out.append(tag)
    page = "".join(out)
    page = page.replace('<html lang="zh-Hans">', f'<html lang="{LANGS[lang]["html"]}">')
    page = page.replace(SITE + "zh/", SITE + d)
    if lang != "zh-Hant":
        for zh_img, img in ZH_ONLY_IMAGES.items():
            page = page.replace(zh_img, img)
    # Links to Felix's other apps: every one of them has the same eight languages.
    page = re.sub(r'href="\.\./\.\./(\w+)/zh/"', rf'href="../../\1/{d}"', page)
    return page


def menu(lang):
    links = []
    for other, p in LANGS.items():
        if other == lang:
            continue
        href = ("../" if LANGS[lang]["dir"] else "") + p["dir"] or "./"
        links.append(f'<a href="{href}" hreflang="{p["html"]}" lang="{p["html"]}">{p["name"]}</a>')
    return ('<details class="langs"><summary class="lang-toggle" aria-label="Language">'
            f'{GLOBE_SVG}<span>{LANGS[lang]["name"]}</span>{CHEVRON_SVG}</summary><div class="langs-menu">' + "".join(links) + "</div></details>")


def head_links(page, lang):
    """Language menu, hreflang links and og:locale tags for all eight pages."""
    page = re.sub(MENU, lambda _: menu(lang), page, count=1, flags=re.S)
    alt = "\n".join([f'<link rel="alternate" hreflang="{p["html"]}" href="{SITE}{p["dir"]}">' for p in LANGS.values()]
                    + [f'<link rel="alternate" hreflang="x-default" href="{SITE}">'])
    page = re.sub(r'(<link rel="alternate" hreflang="[^"]*" href="[^"]*">\n?)+', alt + "\n", page, count=1)
    loc = f'<meta property="og:locale" content="{LANGS[lang]["og"]}">\n' + "\n".join(
        f'<meta property="og:locale:alternate" content="{p["og"]}">' for l, p in LANGS.items() if l != lang)
    page = re.sub(r'<meta property="og:locale" content="[^"]*">(\n<meta property="og:locale:alternate" content="[^"]*">)*', lambda _: loc, page, count=1)
    return page


def sitemap(lastmod):
    links = "".join(f'\n    <xhtml:link rel="alternate" hreflang="{p["html"]}" href="{SITE}{p["dir"]}"/>' for p in LANGS.values())
    links += f'\n    <xhtml:link rel="alternate" hreflang="x-default" href="{SITE}"/>'
    urls = "".join(f"\n  <url>\n    <loc>{SITE}{p['dir']}</loc>\n    <lastmod>{lastmod}</lastmod>{links}\n  </url>" for p in LANGS.values())
    return ('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9" '
            f'xmlns:xhtml="http://www.w3.org/1999/xhtml">{urls}\n</urlset>\n')


def main():
    keys = needed()
    if "--extract" in sys.argv:
        (HERE / "i18n").mkdir(exist_ok=True)
        (HERE / "i18n/_source.json").write_text(json.dumps(keys, ensure_ascii=False, indent=1) + "\n")
        print(f"{len(keys)} keys -> scripts/site/i18n/_source.json")
        return
    tables = {}
    for lang in GENERATED:
        table = json.loads((HERE / f"i18n/{lang}.json").read_text())
        missing = [k for k in keys if k not in table]
        assert not missing, f"{lang}: {len(missing)} untranslated, first: {missing[0][:80]!r}"
        tables[lang] = table
    for lang in LANGS:
        f = DOCS / LANGS[lang]["dir"] / "index.html"
        page = f.read_text() if lang in ("en", "zh") else build(lang, tables[lang])
        page = head_links(page, lang)
        assert "{{" not in page, lang
        f.parent.mkdir(parents=True, exist_ok=True)
        f.write_text(page)
        print(f"{lang}: {f.relative_to(ROOT)} ({len(page):,} bytes)")
    lastmod = re.search(r'<time datetime="([^"]*)"', (DOCS / "index.html").read_text()).group(1)
    (DOCS / "sitemap.xml").write_text(sitemap(lastmod))
    print("sitemap: docs/sitemap.xml")
    sys.dont_write_bytecode = True
    import alternatives  # the unlinked “alternative to X” pages; see alternatives.py
    alternatives.build()


if __name__ == "__main__":
    main()
