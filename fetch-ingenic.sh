#!/bin/bash
# Download Ingenic FTP backup files from NAS with sha1 verification.
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
BASE="${INGENIC_MIRROR:?set INGENIC_MIRROR to the base address of a copy of the ftp.ingenic.cn backup}"
DEST="$HERE/ingenic"
LOG="$HERE/sha1sum.log"
mkdir -p "$DEST"
cd "$DEST" || exit 1

FILES=(
"ftp.ingenic.cn/3sw/01linux/00toolchain/jz-crosstools-src.tar.bz2"
"ftp.ingenic.cn/3sw/01linux/00toolchain/Readme_toolchain"
"ftp.ingenic.cn/3sw/01linux/00toolchain/mipseltools-gcc412-glibc236-lnx26.tar.bz2"
"ftp.ingenic.cn/3sw/01linux/tmp/mipseltools-gcc412-lnx26.tar.bz2"
"ftp.ingenic.cn/3sw/01linux/tmp/mipsel-4.1.2-glibc236-softfloat-20100825.tar.bz2"
"ftp.ingenic.cn/3sw/01linux/tmp/mid-src.tgz"
"ftp.ingenic.cn/3sw/01linux/06docs/20100304/mips_toolchain_guide_EN.pdf"
"ftp.ingenic.cn/3sw/01linux/02kernel/linux-2.6.24/linux-2.6.24.3.tar.bz2"
"ftp.ingenic.cn/3sw/01linux/02kernel/linux-2.6.24/linux-2.6.24.3-jz-20090506.patch.gz"
"ftp.ingenic.cn/3sw/01linux/02kernel/linux-2.6.24/linux-2.6.24.3-jz-20090903.patch.gz"
"ftp.ingenic.cn/3sw/01linux/02kernel/linux-2.6.24/linux-2.6.24.3-jz-20100304.patch.gz"
"ftp.ingenic.cn/3sw/01linux/02kernel/linux-2.6.24/Changelog-linux-2.6.24.3.txt"
"ftp.ingenic.cn/3sw/01linux/04utils/jpeg-6b/jpeg-6b-idctmxu-jz4740-080422.tgz"
"ftp.ingenic.cn/3sw/01linux/04utils/tslib/tslib-jz.tar.gz"
"ftp.ingenic.cn/3sw/01linux/03root/root-jz-20100304.tar.bz2"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/build-qtopia.sh"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/README-1.6"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/qt-embedded-2.3.5.tgz"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/qtopia-1.6.1.tgz"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/qtopia-1.6.1-patch.tgz"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/tmake-1.13.tar.gz"
"ftp.ingenic.cn/3sw/01linux/05apps/qtopia/qt-x11-2.3.2.tar.gz"
)

for f in "${FILES[@]}"; do
    name=$(basename "$f")
    if [ -f "$name" ]; then
        want=$(grep -F "./$f" "$LOG" | awk '{print $1}')
        got=$(sha1sum "$name" | awk '{print $1}')
        if [ -n "$want" ] && [ "$want" = "$got" ]; then
            echo "OK(cached) $name"
            continue
        fi
    fi
    echo "GET $f"
    wget -q --timeout=120 --tries=3 -O "$name.partial" "$BASE/$f" || { echo "FAIL $f"; rm -f "$name.partial"; continue; }
    want=$(grep -F "./$f" "$LOG" | awk '{print $1}')
    got=$(sha1sum "$name.partial" | awk '{print $1}')
    if [ -n "$want" ] && [ "$want" = "$got" ]; then
        mv "$name.partial" "$name"
        echo "OK $name"
    else
        echo "SHA1-MISMATCH $f want=$want got=$got"
        rm -f "$name.partial"
    fi
done
echo DONE
