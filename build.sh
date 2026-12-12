#!/bin/sh
# Builds the applet ZIP (shipped inside the plugin), the plugin ZIP (dist/)
# and repo.xml.
#
#   ./build.sh [base-url]
#
# base-url: where the plugin ZIP can be downloaded.
# Default: GitHub release v<version> of the repo in "git remote origin".
# Versions: plugin in ApodWallpaper/install.xml, applet in APPLET_VERSION.
set -e
cd "$(dirname "$0")"

APPLET_VERSION=$(cat APPLET_VERSION)
VERSION=$(sed -n 's:.*<version>\(.*\)</version>.*:\1:p' ApodWallpaper/install.xml)

if [ -n "$1" ]; then
	BASE_URL=$1
else
	SLUG=$(git remote get-url origin 2>/dev/null | sed -n 's#.*github\.com[:/]\(.*\)$#\1#p' | sed 's#\.git$##')
	[ -n "$SLUG" ] || { echo "No GitHub remote 'origin' - pass a base URL" >&2; exit 1; }
	BASE_URL=https://github.com/$SLUG/releases/download/v$VERSION
fi

# File timestamps in the ZIPs: time of the last commit touching the sources.
# Reproducible, but changes with every release - LMS only recompiles its
# template and string caches when a file's modification time changes.
STAMP=$(git log -1 --format=%ct -- ApodWallpaper applet APPLET_VERSION 2>/dev/null || true)
[ -n "$STAMP" ] || STAMP=$(date +%s)

python3 - "$APPLET_VERSION" "$VERSION" "$BASE_URL" "$STAMP" <<'EOF'
import hashlib, os, sys, zipfile

import time
applet_version, version, base_url = sys.argv[1:4]
stamp = time.gmtime(int(sys.argv[4]))[:6]

def pack(src, dst, skip=()):
    with zipfile.ZipFile(dst, "w", zipfile.ZIP_DEFLATED) as z:
        for root, dirs, files in os.walk(src):
            dirs.sort()
            for f in sorted(files):
                path = os.path.join(root, f)
                rel = os.path.relpath(path, src)
                if any(rel.startswith(s) for s in skip):
                    continue
                info = zipfile.ZipInfo(rel, date_time=stamp)
                info.external_attr = 0o644 << 16
                info.compress_type = zipfile.ZIP_DEFLATED
                z.writestr(info, open(path, "rb").read())

os.makedirs("ApodWallpaper/applet", exist_ok=True)
pack("applet/ApodWallpaper", "ApodWallpaper/applet/ApodWallpaper.zip")
open("ApodWallpaper/applet/version.txt", "w").write(applet_version + "\n")

os.makedirs("dist", exist_ok=True)
plugin_zip = f"dist/ApodWallpaper-{version}.zip"
pack("ApodWallpaper", plugin_zip)
with zipfile.ZipFile(plugin_zip, "a", zipfile.ZIP_DEFLATED) as z:
    info = zipfile.ZipInfo("LICENSE", date_time=stamp)
    info.external_attr = 0o644 << 16
    info.compress_type = zipfile.ZIP_DEFLATED
    z.writestr(info, open("LICENSE", "rb").read())
sha = hashlib.sha1(open(plugin_zip, "rb").read()).hexdigest()

open("repo.xml", "w").write(f"""<?xml version="1.0"?>
<extensions>
	<details>
		<title lang="EN">ApodWallpaper repository</title>
	</details>
	<plugins>
		<plugin name="ApodWallpaper" version="{version}" minTarget="8.0" maxTarget="*">
			<title lang="EN">NASA wallpaper (APOD)</title>
			<title lang="DE">NASA-Hintergrund (APOD)</title>
			<desc lang="EN">NASA Astronomy Picture of the Day as clock wallpaper on Squeezebox Touch and Radio, with an optional caption translated into your language (Ollama or Google Gemini).</desc>
			<desc lang="DE">NASA-Bild des Tages als Hintergrund der Uhr auf Squeezebox Touch und Radio, optional mit Bildunterschrift in deiner Sprache (übersetzt mit Ollama oder Google Gemini).</desc>
			<creator>guggsdu</creator>
			<link>https://forums.lyrion.org/forum/user-forums/3rd-party-software/1846225-announce-apodwallpaper-nasa-picture-of-the-day-as-clock-wallpaper</link>
			<category>tools</category>
			<url>{base_url}/ApodWallpaper-{version}.zip</url>
			<sha>{sha}</sha>
		</plugin>
	</plugins>
</extensions>
""")
print(f"Plugin {version}, Applet {applet_version}: {plugin_zip} sha1 {sha}")
EOF
