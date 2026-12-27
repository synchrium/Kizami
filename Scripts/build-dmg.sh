#!/bin/zsh
#
# 配る dmg を作る。開くと、Kizami と「Applications」が並び、ドラッグで入れられる。
# （zip を開くアプリの違いに左右されず、入れ方もひと目でわかる）
#
# 先に Scripts/build-dist.sh --notarize で dist/Kizami.app を作っておく（中のアプリはそのまま入れる）。
# 使い方: Scripts/build-dmg.sh              署名なし（見た目を試す用）
#         Scripts/build-dmg.sh --notarize   Developer ID で署名して、Apple の公証を受ける（配る用）
# できるもの: dist/Kizami-<バージョン>-mac.dmg
#
set -euo pipefail

NOTARIZE=0
case ${1:-} in
    --notarize) NOTARIZE=1 ;;
    "") ;;
    *) echo "使い方: Scripts/build-dmg.sh [--notarize]"; exit 1 ;;
esac
PROFILE=${NOTARY_PROFILE:-synchrium-notary}

cd "${0:A:h}/.."
APP=$PWD/dist/Kizami.app
[[ -d $APP ]] || { echo "dist/Kizami.app がありません。先に Scripts/build-dist.sh --notarize"; exit 1; }
if (( NOTARIZE )); then
    IDENTITY=$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / {print $2; exit}')
    [[ -n $IDENTITY ]] || { echo "Developer ID Application の証明書がありません"; exit 1; }
    xcrun stapler validate -q "$APP" || { echo "dist/Kizami.app が公証を受けていません"; exit 1; }
fi
if [[ -e $APP/Contents/Resources/pro.js ]]; then echo "Pro 版です。配れません"; exit 1; fi
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP/Contents/Info.plist")
DMG=$PWD/dist/Kizami-$VERSION-mac.dmg
[[ -d /Volumes/Kizami ]] && { echo "/Volumes/Kizami を先に取り出してください"; exit 1; }

# 作業は一時フォルダで（窓の配置を覚える .DS_Store に、元の場所が残ることがあるため、ホームの下では作らない）
WORK=$(mktemp -d)
cleanup() { hdiutil detach /Volumes/Kizami -quiet 2>/dev/null || true; rm -rf "$WORK"; }
trap cleanup EXIT

# 背景の絵：ふつうの画面用と Retina 用を 1 つの tiff にまとめる
rsvg-convert -w 640 Design/dmg/background.svg -o "$WORK/bg.png"
rsvg-convert -w 1280 Design/dmg/background.svg -o "$WORK/bg@2x.png"
sips -s dpiWidth 144 -s dpiHeight 144 "$WORK/bg@2x.png" >/dev/null
tiffutil -cathidpicheck "$WORK/bg.png" "$WORK/bg@2x.png" -out "$WORK/background.tiff" 2>/dev/null

# 書き込める dmg を作り、中身を並べる
SIZE=$(( $(du -sm "$APP" | cut -f1) + 20 ))
hdiutil create -size ${SIZE}m -fs HFS+ -volname Kizami -quiet "$WORK/rw.dmg"
hdiutil attach "$WORK/rw.dmg" -readwrite -noautoopen -quiet
ditto --norsrc --noextattr --noacl "$APP" /Volumes/Kizami/Kizami.app
ln -s /Applications /Volumes/Kizami/Applications
mkdir /Volumes/Kizami/.background
cp "$WORK/background.tiff" /Volumes/Kizami/.background/

# 窓の大きさ・アイコンの位置・背景は、Finder に覚えさせる
osascript >/dev/null <<'A'
tell application "Finder"
    tell disk "Kizami"
        open
        set w to container window
        set current view of w to icon view
        set toolbar visible of w to false
        set statusbar visible of w to false
        set pathbar visible of w to false
        set bounds of w to {300, 200, 940, 628}
        set o to icon view options of w
        set arrangement of o to not arranged
        set icon size of o to 128
        set text size of o to 13
        set background picture of o to file ".background:background.tiff"
        set position of item "Kizami.app" of w to {170, 205}
        set position of item "Applications" of w to {470, 205}
        update without registering applications
        delay 1
        close
    end tell
end tell
A
# Finder は窓を閉じた直後に配置（.DS_Store）を書くが、数秒後に初期値で上書きしてしまうことがある（macOS 27）。
# 正しく書かれたところで控えを取り、Finder に見せずに（-nobrowse）開き直して戻す
STORE=/Volumes/Kizami/.DS_Store
good() { LC_ALL=C grep -qa "backgroundImageAlias" "$1" && LC_ALL=C grep -qa "{640, 428}" "$1"; }
for i in {1..100}; do
    cp "$STORE" "$WORK/DS_Store" 2>/dev/null && good "$WORK/DS_Store" && break
    sleep 0.1
done
good "$WORK/DS_Store" || { echo "窓の配置を保存できませんでした"; exit 1; }
hdiutil detach /Volumes/Kizami -quiet || { sleep 2; hdiutil detach /Volumes/Kizami -quiet; }
hdiutil attach "$WORK/rw.dmg" -readwrite -nobrowse -noautoopen -quiet
cp "$WORK/DS_Store" "$STORE"
rm -rf /Volumes/Kizami/.fseventsd /Volumes/Kizami/.Trashes

# 確かめる：アプリが壊れていないこと・配置のファイルにユーザー名が残っていないこと（UTF-16 でも探す）
codesign --verify --deep --strict /Volumes/Kizami/Kizami.app
if /usr/bin/python3 -I -c '
import sys
b = open(sys.argv[1], "rb").read(); n = sys.argv[2]
sys.exit(0 if any(n.encode(e) in b for e in ("utf-8", "utf-16-be", "utf-16-le")) else 1)' /Volumes/Kizami/.DS_Store "$(id -un)"; then
    echo "窓の配置のファイルにユーザー名が入っています"; exit 1
fi
echo "個人の情報: なし"

hdiutil detach /Volumes/Kizami -quiet || { sleep 2; hdiutil detach /Volumes/Kizami -quiet; }
rm -f "$DMG"
hdiutil convert "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG" -quiet

if (( NOTARIZE )); then
    echo "--- 公証"
    codesign --timestamp --sign "$IDENTITY" "$DMG"
    RESULT=$(xcrun notarytool submit "$DMG" --keychain-profile "$PROFILE" --wait --timeout 30m --output-format json) || true
    STATUS=$(print -r -- "$RESULT" | plutil -extract status raw - 2>/dev/null || true)
    ID=$(print -r -- "$RESULT" | plutil -extract id raw - 2>/dev/null || true)
    echo "結果: ${STATUS:-不明}（$ID）"
    if [[ $STATUS != Accepted ]]; then
        print -r -- "$RESULT"
        [[ -n $ID ]] && xcrun notarytool log "$ID" --keychain-profile "$PROFILE" || true
        exit 1
    fi
    xcrun stapler staple -q "$DMG"
    xcrun stapler validate -q "$DMG" && echo "合格の印: OK"
    # ダウンロードして開くときと同じ判定
    spctl --assess --type open --context context:primary-signature -vv "$DMG" 2>&1 | grep -E "accepted|rejected|source="
fi
echo "--- できたもの"
ls -l "$DMG"
shasum -a 256 "$DMG"
