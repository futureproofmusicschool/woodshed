#!/bin/sh
# Fetches the two typefaces Woodshed uses from Fontshare (free, but not ours to
# redistribute, so they are not in the repo) and caches them in Fonts/.
#
# Xcode runs this as a build phase; when it does, the fonts are also copied into
# the app. You can run it by hand too: sh tools/get_fonts.sh
#
# Without network access the build still succeeds and the app uses the system font.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CACHE="$ROOT/Fonts"
mkdir -p "$CACHE"

fetch() { # family slug, path of the file inside Fontshare's zip
    name="$(basename "$2")"
    [ -f "$CACHE/$name" ] && return 0
    tmp="$(mktemp -d)"
    if curl -fsSL --max-time 60 -o "$tmp/font.zip" "https://api.fontshare.com/v2/fonts/download/$1" \
        && unzip -qo "$tmp/font.zip" "$2" -d "$tmp"; then
        mv "$tmp/$2" "$CACHE/$name"
        echo "Downloaded $name"
    else
        echo "warning: couldn't download $name from Fontshare; Woodshed will use the system font."
    fi
    rm -rf "$tmp"
}

fetch satoshi Satoshi_Complete/Fonts/TTF/Satoshi-Variable.ttf
fetch tanker Tanker_Complete/Fonts/OTF/Tanker-Regular.otf

# Inside an Xcode build: put whatever we have into the app's Resources.
if [ -n "${TARGET_BUILD_DIR:-}" ] && [ -n "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]; then
    DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
    mkdir -p "$DEST"
    for f in "$CACHE"/Satoshi-Variable.ttf "$CACHE"/Tanker-Regular.otf; do
        [ -f "$f" ] && cp "$f" "$DEST/"
    done
fi
exit 0
