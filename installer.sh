#!/bin/sh
# TiviEPG installer - Design & development by OpesBoy
# wget -q --no-check-certificate "https://raw.githubusercontent.com/opesboy/TiviEPG/main/installer.sh" -O - | /bin/sh

BASE="https://raw.githubusercontent.com/opesboy/TiviEPG/main"
PKG="enigma2-plugin-extensions-tiviepg"
TMP="/tmp/tiviepg_install"

echo "=============================================="
echo "   TiviEPG installer  -  by OpesBoy"
echo "=============================================="

dl() {
    rm -f "$2"
    wget -q --no-check-certificate -O "$2" "$1" 2>/dev/null
    [ -s "$2" ] || wget -q -O "$2" "$1" 2>/dev/null
    [ -s "$2" ] || curl -s -k -L -o "$2" "$1" 2>/dev/null
    [ -s "$2" ]
}

rm -rf "${TMP:?}"
mkdir -p "$TMP" && cd "$TMP" || { echo "Cannot use $TMP"; exit 1; }

# update.json from the GitHub API first: raw.githubusercontent.com can serve a copy up to
# 5 minutes old right after a release. raw stays the fallback.
API="https://api.github.com/repos/opesboy/TiviEPG/contents/update.json?ref=main"
api_json() {
    rm -f "$1"
    wget -q --no-check-certificate --header "Accept: application/vnd.github.raw" -O "$1" "$API" 2>/dev/null
    grep -q '"revision"' "$1" 2>/dev/null || curl -s -k -L -H "Accept: application/vnd.github.raw" -o "$1" "$API" 2>/dev/null
    grep -q '"revision"' "$1" 2>/dev/null
}

if ! api_json update.json && ! dl "$BASE/update.json" update.json; then
    echo "Cannot download update.json - check the internet connection."
    exit 1
fi

VER=$(sed -n 's/.*"version": *"\([^"]*\)".*/\1/p' update.json | head -n 1)
if [ -z "$VER" ]; then
    echo "Cannot read the version from update.json."
    exit 1
fi

# DreamOS is a dpkg/apt system; its "opkg" (when present) is only an apt wrapper that refuses .ipk.
# An image with opkg's own files is an opkg image even when dpkg is there too (Dreambox + OpenATV).
OPKG_IMAGE=0
if [ -d /etc/opkg ] || [ -f /var/lib/opkg/status ] || [ -f /usr/lib/opkg/status ]; then
    OPKG_IMAGE=1
fi
if command -v dpkg >/dev/null 2>&1 && [ -f /var/lib/dpkg/status ] && [ "$OPKG_IMAGE" = 0 ]; then
    EXT="deb"
elif command -v opkg >/dev/null 2>&1; then
    EXT="ipk"
elif command -v dpkg >/dev/null 2>&1; then
    EXT="deb"
else
    echo "No package manager (opkg / dpkg) found."
    exit 1
fi

FILE="${PKG}_${VER}_all.${EXT}"
echo "Version : $VER"
echo "Package : $FILE"

if ! dl "$BASE/$FILE" "$FILE"; then
    echo "Download failed: $FILE"
    exit 1
fi

# SHA-256 from update.json (the line after "url" in the "ipk" / "deb" entry)
SHA=$(grep -A 3 "\"$EXT\"" update.json | sed -n 's/.*"sha256": *"\([a-fA-F0-9]\{64\}\)".*/\1/p' | head -n 1)
if command -v sha256sum >/dev/null 2>&1 && [ -n "$SHA" ]; then
    GOT=$(sha256sum "$FILE" | cut -d ' ' -f 1)
    if [ "$GOT" != "$SHA" ]; then
        echo "SHA-256 mismatch - installation cancelled."
        rm -rf "${TMP:?}"
        exit 1
    fi
    echo "SHA-256 verified."
else
    echo "sha256sum not available - checksum not verified."
fi

echo "Installing..."
if [ "$EXT" = "ipk" ]; then
    opkg install --force-reinstall --force-downgrade "$TMP/$FILE"
else
    dpkg -i --force-downgrade "$TMP/$FILE" || apt-get -f -y install
fi
RC=$?
cd /
rm -rf "${TMP:?}"

if [ $RC -ne 0 ]; then
    echo "Installation failed."
    exit 1
fi

echo "=============================================="
echo "   TiviEPG $VER installed."
echo "   The GUI restarts in 3 seconds."
echo "=============================================="
# Restart in the background, after this script has returned: a web terminal running inside
# enigma2 (e.g. TiviMateE2 Web) then gets the whole output instead of a network error.
RESTART='sleep 3; if command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]; then systemctl restart enigma2; else killall -9 enigma2; fi'
if command -v setsid >/dev/null 2>&1; then
    setsid sh -c "$RESTART" </dev/null >/dev/null 2>&1 &
elif command -v nohup >/dev/null 2>&1; then
    nohup sh -c "$RESTART" </dev/null >/dev/null 2>&1 &
else
    sh -c "$RESTART" </dev/null >/dev/null 2>&1 &
fi
exit 0
