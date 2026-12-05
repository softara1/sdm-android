import glob
import os
import sys
from PIL import Image
OLD = "Mister Download Manager"
NEW_EN = "SDM - Sudan Download Manager"
NEW_AR = "منزّل سودان"
FORUM = "https://softara.yoo7.com"
def fail(msg):
    print("REBRAND FAILED:", msg)
    sys.exit(1)
# 1. Launcher name: android strings.xml first (so the global rename below skips it).
p = "android/app/src/main/res/values/strings.xml"
s = open(p, encoding="utf-8").read()
anchor = '<string name="app_name" translatable="false">Mister Download Manager</string>'
if anchor not in s:
    fail("app_name anchor missing")
s = s.replace(anchor, '<string name="app_name" translatable="false">SDM</string>')
open(p, "w", encoding="utf-8").write(s)
os.makedirs("android/app/src/main/res/values-ar", exist_ok=True)
open("android/app/src/main/res/values-ar/strings.xml", "w", encoding="utf-8").write(
    '<?xml version="1.0" encoding="utf-8"?>\n<resources>\n'
    '    <string name="app_name">منزّل سودان</string>\n</resources>\n')
print("app_name set (SDM / منزّل سودان)")
# 2. Global rename in text files under crates/ and android/ (not the strings.xml done above).
skip = os.path.abspath(p)
count = 0
for base in ("crates", "android"):
    for dp, _dn, fn in os.walk(base):
        for f in fn:
            fp = os.path.join(dp, f)
            if os.path.abspath(fp) == skip:
                continue
            try:
                s = open(fp, encoding="utf-8").read()
            except (UnicodeDecodeError, ValueError):
                continue
            if OLD in s:
                open(fp, "w", encoding="utf-8").write(s.replace(OLD, NEW_EN))
                count += 1
print("renamed in", count, "files under crates/ and android/")
# 3. i18n catalogs: source column -> NEW_EN everywhere; translation column -> NEW_EN,
#    except Arabic whose translation column -> NEW_AR.
for tp in glob.glob("i18n/*.tsv"):
    is_ar = tp.endswith("/ar.tsv") or tp.endswith("\\ar.tsv")
    out = []
    for line in open(tp, encoding="utf-8").read().split("\n"):
        if OLD not in line:
            out.append(line)
            continue
        if line.startswith("#"):
            out.append(line.replace(OLD, NEW_EN))
            continue
        cols = line.split("\t")
        for i in (1, 2):
            if i < len(cols):
                cols[i] = cols[i].replace(OLD, NEW_AR if (is_ar and i == 2) else NEW_EN)
        out.append("\t".join(cols))
    open(tp, "w", encoding="utf-8").write("\n".join(out))
print("catalogs renamed")
def append_rows(path, rows):
    s = open(path, encoding="utf-8").read()
    if "Softara team" in s:
        return
    if not s.endswith("\n"):
        s += "\n"
    for src, dst in rows:
        s += "\t%s\t%s\n" % (src, dst)
    open(path, "w", encoding="utf-8").write(s)
append_rows("i18n/en.tsv", [("Softara team", "Softara team"), ("Support", "Support")])
append_rows("i18n/ar.tsv", [("Softara team", "فريق سوفتارا"), ("Support", "الدعم")])
print("Softara rows added to en.tsv and ar.tsv")
# 4. Icons from /tmp/icon.png (RGBA logo, transparent corners).
im = Image.open("/tmp/icon.png").convert("RGBA")
legacy = {"mdpi": 48, "hdpi": 72, "xhdpi": 96, "xxhdpi": 144, "xxxhdpi": 192}
for d, sz in legacy.items():
    im.resize((sz, sz), Image.LANCZOS).save(
        "android/app/src/main/res/mipmap-%s/ic_launcher.png" % d)
fg = {"mdpi": 108, "hdpi": 162, "xhdpi": 216, "xxhdpi": 324, "xxxhdpi": 432}
for d, sz in fg.items():
    canvas = Image.new("RGBA", (sz, sz), (0, 0, 0, 0))
    inner = int(sz * 2 / 3)
    logo = im.resize((inner, inner), Image.LANCZOS)
    off = (sz - inner) // 2
    canvas.alpha_composite(logo, (off, off))
    canvas.save("android/app/src/main/res/mipmap-%s/ic_launcher_foreground.png" % d)
os.makedirs("android/app/src/main/res/mipmap-anydpi-v26", exist_ok=True)
open("android/app/src/main/res/mipmap-anydpi-v26/ic_launcher.xml", "w", encoding="utf-8").write(
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">\n'
    '    <background android:drawable="@color/ic_launcher_background"/>\n'
    '    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>\n'
    '</adaptive-icon>\n')
open("android/app/src/main/res/values/ic_launcher_background.xml", "w", encoding="utf-8").write(
    '<?xml version="1.0" encoding="utf-8"?>\n'
    '<resources>\n'
    '    <color name="ic_launcher_background">#FFFFFF</color>\n'
    '</resources>\n')
for sz in (16, 20, 24, 32, 48, 64, 128, 256):
    im.resize((sz, sz), Image.LANCZOS).save(
        "crates/app/assets/icons/app/mdm-%d.png" % sz)
print("icons written (launcher, adaptive, in-app)")
# 5. About screen: Softara credit line after the author/contributors line, and a
#    Support row after the Help row, both linking to the Softara forum.
p = "crates/app/src/phoneoptions.rs"
s = open(p, encoding="utf-8").read()
anchor_a = "        kit::divider(ui, 0.0);\n        let id = |k: &str| egui::Id::unique((\"phone-about-row\", k));"
credit = (
    "        // SDM: the Softara team's credit, one linked line to the Softara forum.\n"
    "        let sdm_credit: Vec<(&str, bool)> =\n"
    "            vec![(crate::i18n::t(crate::i18n::mark(\"Softara team\")), true)];\n"
    "        if linked_line(ui, egui::Id::unique(\"phone-about-sdm\"), &sdm_credit).is_some() {\n"
    "            crate::launch::open(\"https://softara.yoo7.com\");\n"
    "        }\n"
)
if s.count(anchor_a) != 1:
    fail("credit anchor not unique/found")
s = s.replace(anchor_a, credit + anchor_a)
anchor_b = (
    "        let r = Row::new(crate::i18n::t(\"Help\")).icon(Ico::Info);\n"
    "        if kit::row(ui, id(\"help\"), &r).clicked() {\n"
    "            self.run(Cmd::HelpPage(\"README.md\"), None, &ui.ctx().clone());\n"
    "        }\n"
)
support = (
    "        // SDM: support is the Softara forum.\n"
    "        let r = Row::new(crate::i18n::t(\"Support\")).icon(Ico::Globe);\n"
    "        if kit::row(ui, id(\"support\"), &r).clicked() {\n"
    "            crate::launch::open(\"https://softara.yoo7.com\");\n"
    "        }\n"
)
if s.count(anchor_b) != 1:
    fail("help-row anchor not unique/found")
s = s.replace(anchor_b, anchor_b + support)
open(p, "w", encoding="utf-8").write(s)
print("About screen: credit line + Support row inserted")
# 6. applicationId -> org.softara.sdm (namespace unchanged).
p = "android/app/build.gradle.kts"
s = open(p, encoding="utf-8").read()
old = 'applicationId = "com.misterdownloadmanager.android"'
if s.count(old) != 1:
    fail("applicationId anchor not unique/found")
s = s.replace(old, 'applicationId = "org.softara.sdm"')
open(p, "w", encoding="utf-8").write(s)
print("applicationId set to org.softara.sdm")
print("REBRAND OK")

