#!/bin/zsh
#
# 配る用の Kizami.app を作る（Apple Developer Program なし・アドホック署名、Intel と Apple silicon の両方入り）。
#
# 普段の Release ビルドは Xcode の Personal Team の証明書（Apple Development）で署名されていて、
# 署名の名前に Apple ID のメールアドレスと Team ID が入る。配るものにはそれを入れないため、
# 名前の無い「アドホック署名」（codesign -s -）でビルドし直す。
#
# 使い方: Scripts/build-dist.sh              アドホック署名（手元で試す用）
#         Scripts/build-dist.sh --notarize   Developer ID で署名して、Apple の公証を受ける（配る用）
# 公証には、キーチェーンに次の 2 つが要る（どちらも名前や番号をスクリプトに書かない）：
#   - Developer ID Application の証明書
#   - xcrun notarytool store-credentials で登録した認証情報（名前は synchrium-notary。NOTARY_PROFILE で変えられる）
# 公開用のフォルダー（Kizami-public）で動かすと無料版になる（Pro の処理が無いので）。
# 開発用では Pro 版になるため、--notarize はできないようにしてある。
# できるもの: dist/Kizami.app と dist/Kizami-<バージョン>-mac.zip
#
set -euo pipefail

NOTARIZE=0
case ${1:-} in
    --notarize) NOTARIZE=1 ;;
    "") ;;
    *) echo "使い方: Scripts/build-dist.sh [--notarize]"; exit 1 ;;
esac
PROFILE=${NOTARY_PROFILE:-synchrium-notary}
if (( NOTARIZE )); then
    # 先に確かめる（ビルドしてから足りないと分かるのを避ける）
    IDENTITY=$(security find-identity -v -p codesigning | awk '/"Developer ID Application: / {print $2; exit}')
    [[ -n $IDENTITY ]] || { echo "Developer ID Application の証明書がありません"; exit 1; }
    xcrun notarytool history --keychain-profile "$PROFILE" >/dev/null || { echo "公証の認証情報（$PROFILE）を使えません"; exit 1; }
fi

cd "${0:A:h}/.."
if (( NOTARIZE )) && [[ -e Kizami/pro.js ]]; then
    echo "開発用（Pro の処理入り）です。公開用のフォルダーで動かしてください"; exit 1
fi
ROOT=$PWD
DERIVED=$ROOT/DerivedData/Kizami-dist
DIST=$ROOT/dist
LSREGISTER=/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister

# 前に作った .app と zip だけを消す。dist に置いたほかのもの（スクショなど）は消さない
mkdir -p "$DIST"
rm -rf "$DIST/Kizami.app" "$DIST"/Kizami-*.zip(N)

# アドホック署名でビルドする。
# ENABLE_CODE_COVERAGE=NO：テストのカバレッジの仕込みを入れない（入れるとソースの場所 /Users/… が実行ファイルに残る）
# DEPLOYMENT_POSTPROCESSING=YES：デバッグ用の地図（.o とソースの場所の一覧）を削る。archive のときと同じ strip
xcodebuild -project Kizami.xcodeproj -scheme Kizami -configuration Release \
    -derivedDataPath "$DERIVED" \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= \
    ARCHS="arm64 x86_64" ONLY_ACTIVE_ARCH=NO \
    ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO DEPLOYMENT_POSTPROCESSING=YES \
    PROVISIONING_PROFILE_SPECIFIER= \
    build | grep -E "error:|warning: .*sign|BUILD" || true

APP=$DERIVED/Build/Products/Release/Kizami.app
[[ -d $APP ]] || { echo "ビルドに失敗しました"; exit 1; }

# ビルドの最後に Xcode が LaunchServices に登録するので、外す
# （残ると、ここの Kizami がログイン時の起動などで使われてしまうことがある）
"$LSREGISTER" -u "$APP" 2>/dev/null || true

ditto "$APP" "$DIST/Kizami.app"
[[ -e $DIST/Kizami.app/Contents/Resources/pro.js ]] && echo "版: Pro（配らない）" || echo "版: 無料版"

# 確かめる：署名に名前が無いこと・個人の情報が入っていないこと
echo "--- 署名"
codesign -dvv "$DIST/Kizami.app" 2>&1 | grep -E "Signature|Authority|TeamIdentifier" || true
codesign --verify --deep --strict "$DIST/Kizami.app" && echo "署名の検証: OK"
# 探す文字：この Mac のユーザー名、ソースの場所（/Users/…）、
# キーチェーンにある署名用の証明書の名前に入っているメール・証明書の ID・Team ID、プロジェクトの Team ID。
# 名前をスクリプトに直接書くと、それ自体がリポジトリに残ってしまうので、その場で調べる
words=("$(id -un)" "/Users/")
identities=$(security find-identity -v -p codesigning 2>/dev/null || true)
words+=(${(f)"$(print -r -- "$identities" | grep -oE '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+' | sort -u)"})
words+=(${(f)"$(print -r -- "$identities" | grep -oE '\([A-Z0-9]{10}\)' | tr -d '()' | sort -u)"})
words+=(${(f)"$(security find-certificate -a -p -c "Apple Development" 2>/dev/null \
    | openssl x509 -noout -subject 2>/dev/null | grep -oE 'OU *= *[A-Z0-9]{10}' | grep -oE '[A-Z0-9]{10}$' | sort -u)"})
words+=(${(f)"$(sed -nE 's/.*"DEVELOPMENT_TEAM": "([A-Z0-9]+)".*/\1/p' Kizami.xcodeproj/project.xcproj | sort -u)"})
words=(${words:#})   # 空のものを除く
args=()
for w in $words; do args+=(-e "$w"); done
echo "探す文字: ${#words} 個"
if LC_ALL=C /usr/bin/grep -rlaF "${args[@]}" "$DIST/Kizami.app"; then
    echo "個人の情報が入っています。配らないでください"
    exit 1
fi
echo "個人の情報: なし"

# サンドボックスの外で動かす（中だと、会話のパネルから Claude Code を動かせない）
if codesign -d --entitlements - --xml "$DIST/Kizami.app" 2>/dev/null | grep -q "com.apple.security.app-sandbox"; then
    echo "アプリがサンドボックスの中になっています"
    exit 1
fi
echo "サンドボックス: 外（OK）"

# Intel と Apple silicon の両方が入っていること
ARCHS_IN=$(lipo -archs "$DIST/Kizami.app/Contents/MacOS/Kizami")
[[ $ARCHS_IN == *x86_64* && $ARCHS_IN == *arm64* ]] || { echo "Universal になっていません: $ARCHS_IN"; exit 1; }
echo "Universal: $ARCHS_IN"

# 配る zip。ditto は .app の中のシンボリックリンクを保つ。
# --norsrc --noextattr --noacl：拡張属性などを入れない（入れると「._Contents」のような ._ で始まる
# ファイルとして zip に入り、アーカイブユーティリティ以外（Kizami や Windows）ではそのまま見えてしまう。
# 署名は拡張属性ではなく _CodeSignature などのファイルにあるので、外しても困らない）
VERSION=$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$DIST/Kizami.app/Contents/Info.plist")
pack() { ditto -c -k --norsrc --noextattr --noacl --keepParent "$DIST/Kizami.app" "$1"; }

# 公証：Developer ID で署名し直し、Apple に送って検査を受け、合格の印（チケット）をアプリに付ける。
# 個人の情報の検査は、この前（アドホック署名のとき）に済ませている。Developer ID の署名には登録した名前と Team ID が必ず入る
if (( NOTARIZE )); then
    echo "--- 公証"
    codesign --force --options runtime --timestamp --sign "$IDENTITY" "$DIST/Kizami.app"
    codesign --verify --deep --strict "$DIST/Kizami.app"
    UPLOAD=$(mktemp -d)/Kizami-$VERSION-mac.zip
    pack "$UPLOAD"
    RESULT=$(xcrun notarytool submit "$UPLOAD" --keychain-profile "$PROFILE" --wait --timeout 30m --output-format json) || true
    rm -rf "${UPLOAD:h}"
    STATUS=$(print -r -- "$RESULT" | plutil -extract status raw - 2>/dev/null || true)
    ID=$(print -r -- "$RESULT" | plutil -extract id raw - 2>/dev/null || true)
    echo "結果: ${STATUS:-不明}（$ID）"
    if [[ $STATUS != Accepted ]]; then
        print -r -- "$RESULT"
        [[ -n $ID ]] && xcrun notarytool log "$ID" --keychain-profile "$PROFILE" || true
        exit 1
    fi
    xcrun stapler staple -q "$DIST/Kizami.app"
    xcrun stapler validate -q "$DIST/Kizami.app" && echo "合格の印: OK"
    # ダウンロードして開くときと同じ判定
    spctl --assess --type execute -vv "$DIST/Kizami.app" 2>&1 | grep -E "accepted|rejected|source="
    spctl --assess --type execute "$DIST/Kizami.app"
    touch "$DIST/Kizami.app"
fi

pack "$DIST/Kizami-$VERSION-mac.zip"
if zipinfo -1 "$DIST/Kizami-$VERSION-mac.zip" | grep -qE '(^|/)\._'; then
    echo "zip に ._ で始まるファイルが入っています"
    exit 1
fi
echo "--- できたもの"
ls -l "$DIST"
