#!/bin/zsh
#
# 会社の PC に持っていく Kizami（Windows）を作る（Mac で実行。.NET を入れていない PC でも動く 1 つの exe）。
# 作りは matome・Tejun と同じ（個人の情報が入っていないかも確かめる）。
#
# 未署名（コード署名の証明書は有料なので）。初めて開くときは SmartScreen の警告が出る。
# 配るものに、この Mac のユーザー名やソースの場所（/Users/…）が入らないよう、
# デバッグ情報を入れずにビルドし、最後に中身を探して確かめる。
#
# 使い方: Windows/Scripts/build-dist.sh（Pro）／ KIZAMI_FREE=1 Windows/Scripts/build-dist.sh（無料版）
# できるもの: Windows/dist/Kizami-<バージョン>-windows-x64.zip と -arm64.zip（無料版は Kizami-free-…、中身は Kizami.exe）
#
set -euo pipefail

cd "${0:A:h}/.."
ROOT=$PWD
DIST=$ROOT/dist
VERSION=$(sed -nE 's|.*<Version>([^<]+)</Version>.*|\1|p' Kizami/Kizami.csproj)
[[ -n $VERSION ]] || { echo "バージョンが見つかりません"; exit 1; }
# 0.1.0 → 0.1（Mac 版の zip の名前に合わせる）
SHORT=${VERSION%.0}
# 無料版（GitHub で配る版）か Pro か
if [[ ${KIZAMI_FREE:-0} == 1 ]]; then NAME=Kizami-free; EXTRA=(-p:KizamiFree=true); else NAME=Kizami; EXTRA=(); fi
echo "--- 版: $NAME"

# 前に作った zip と作業用のフォルダだけを消す。dist に置いたほかのもの（スクショなど）は消さない
mkdir -p "$DIST"
rm -rf "$DIST"/$NAME-[0-9]*.zip(N) "$DIST"/build-*(N) "$DIST"/check-*(N) "$DIST"/$NAME-[0-9]*-windows-*(N/)

for RID in x64 arm64; do
    OUT=$DIST/build-$RID
    echo "--- win-$RID をビルド"
    # Release：タイトルにビルドした日時を出さない
    # DebugType=none：デバッグ情報（ソースの場所 /Users/… が入る）を入れない
    # ContinuousIntegrationBuild：ビルドした場所に左右されない中身にする
    dotnet publish Kizami/Kizami.csproj -c Release -r win-$RID --self-contained true \
        -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true \
        -p:EnableCompressionInSingleFile=true \
        -p:DebugType=none -p:DebugSymbols=false -p:ContinuousIntegrationBuild=true \
        -p:GenerateDocumentationFile=false "${EXTRA[@]}" \
        -o "$OUT" -nologo -v q | grep -E "error|warning" || true
    [[ -f $OUT/Kizami.exe ]] || { echo "ビルドに失敗しました（win-$RID）"; exit 1; }

    # 確かめる：この Mac のユーザー名・ソースの場所が入っていないこと
    # （圧縮した exe は中が読めないので、圧縮しないで作った中身を別に作って調べる）
    CHECK=$DIST/check-$RID
    dotnet publish Kizami/Kizami.csproj -c Release -r win-$RID --self-contained false \
        -p:DebugType=none -p:DebugSymbols=false -p:ContinuousIntegrationBuild=true "${EXTRA[@]}" \
        -o "$CHECK" -nologo -v q >/dev/null
    found=0
    for w in "$(id -un)" "/Users/"; do
        if LC_ALL=C grep -rl -- "$w" "$CHECK" "$OUT" >/dev/null 2>&1; then
            echo "見つかった: $w"; LC_ALL=C grep -rl -- "$w" "$CHECK" "$OUT"; found=1
        fi
    done
    (( found )) && { echo "個人の情報が入っています。配らないでください"; exit 1; }
    echo "個人の情報: なし"

    PKG=$DIST/$NAME-$SHORT-windows-$RID
    mkdir -p "$PKG"
    cp "$OUT/Kizami.exe" "$PKG/"
    (cd "$DIST" && zip -qr -X "$NAME-$SHORT-windows-$RID.zip" "$NAME-$SHORT-windows-$RID")
    rm -rf "$OUT" "$CHECK" "$PKG"
done

dotnet build-server shutdown >/dev/null 2>&1 || true
echo "--- できたもの"
ls -lh "$DIST"/*.zip
