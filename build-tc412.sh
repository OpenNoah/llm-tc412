#!/bin/bash
# build-tc412.sh — native x86_64 rebuild of the Ingenic mipsel-linux toolchain
# (binutils-2.17 + gcc-4.1.2 + glibc-2.3.6), following the recipe in the Ingenic
# "mips_toolchain_guide" (see guide.txt / README.md).
#
# Resumable: each stage writes build/stageN.done when complete; rerunning skips
# finished stages (delete the marker to redo a stage).
#
# Usage: ./build-tc412.sh [stage ...]     (default: all)
set -eu

ROOT="$(cd "$(dirname "$0")" && pwd)"          # .../build/tc412
WS="$(cd "$ROOT/../.." && pwd)"                # workspace root
SRC="$ROOT/src"
BUILD="$ROOT/build"
INSTALL="$ROOT/install"
LOGS="$ROOT/logs"
HDRS="$BUILD/linux-headers-2.6.24.3"
JOBS="${JOBS:-$(nproc)}"

BINUTILS_VER=binutils-2.17
GCC_VER=gcc-4.1.2
GLIBC_VER=glibc-2.3.6

# Host-side flags: gcc 14 compiles 2003-2006 era sources. -fpermissive downgrades
# gcc14's new C conformance errors (implicit-int, implicit-function-declaration,
# int-conversion, ...) back to warnings; -std=gnu89 keeps old C semantics;
# -U_FORTIFY_SOURCE avoids Debian's default _FORTIFY_SOURCE clashing with old code.
HCF="-O2 -std=gnu89 -fpermissive -fcommon -U_FORTIFY_SOURCE -w"
HXXF="-O2 -std=gnu++98 -fpermissive -fcommon -U_FORTIFY_SOURCE -w"

mkdir -p "$BUILD" "$LOGS" "$INSTALL"

stage() {  # stage N description
    local n="$1"; shift
    local mark="$BUILD/stage$n.done"
    if [ -f "$mark" ] && [ "${FORCE:-}" != "1" ]; then
        echo "== stage $n ($*): already done (rm $mark to redo)"
        return 0
    fi
    echo "== stage $n: $*"
    "$@" > "$LOGS/stage$n.log" 2>&1 || {
        echo "!! stage $n FAILED — see $LOGS/stage$n.log"; tail -30 "$LOGS/stage$n.log"; exit 1; }
    touch "$mark"
    echo "== stage $n: OK (log: $LOGS/stage$n.log)"
}

# ---------------------------------------------------------------- stage 0: unpack
s0_unpack() {
    cd "$BUILD"
    [ -d "$BINUTILS_VER" ] || tar xjf "$SRC/$BINUTILS_VER.tar.bz2"
    if [ ! -d "$GCC_VER-boot" ]; then
        mkdir -p "$GCC_VER-boot"
        tar xjf "$SRC/$GCC_VER.tar.bz2" -C "$GCC_VER-boot" --strip-components=1
        # Ingenic libiberty strsignal fix (guide + build-mips-cross-tools.sh)
        sed -i -e 's/#ifndef HAVE_PSIGNAL/#if 0/g' "$GCC_VER-boot/libiberty/strsignal.c"
    fi
    if [ ! -d "$GLIBC_VER" ]; then
        tar xzf "$SRC/$GLIBC_VER.tar.gz"
        cd "$GLIBC_VER"
        tar xjf "$SRC/glibc-ports-2.3.6.tar.bz2"
        mv glibc-ports-2.3.6 ports
        # glibc-linuxthreads-2.3.6: the GNU full tarball already ships linuxthreads/;
        # verify rather than extract (Ingenic tarballs were stripped, ours is not).
        [ -d linuxthreads ] || { tar xzf "$SRC/glibc-linuxthreads-2.3.6.tar.gz"; }
        # Ingenic's glibc-2.3.6-jz.patch is NOT in any available bundle (see README).
        rm -rf nptl nptl_db    # guide: linuxthreads only, like the prebuilt package
        cd "$BUILD"
    fi
    [ -d "$HDRS" ] || tar xjf "$ROOT/ingenic-x/jz-crosstools-src/linux-kernel-headers/linux-headers-2.6.24.3.tar.bz2" -C "$BUILD"
    # final-gcc source tree (fresh, per guide)
    if [ ! -d "$GCC_VER-final" ]; then
        mkdir -p "$GCC_VER-final"
        tar xjf "$SRC/$GCC_VER.tar.bz2" -C "$GCC_VER-final" --strip-components=1
        sed -i -e 's/#ifndef HAVE_PSIGNAL/#if 0/g' "$GCC_VER-final/libiberty/strsignal.c"
        ( cd "$GCC_VER-final" && patch -p0 < "$ROOT/ingenic-x/jz-crosstools-src/gcc/gcc-4.1_bug27067.patch" )
    fi
}

# ------------------------------------------------------------- stage 1: binutils
s1_binutils() {
    cd "$BUILD"
    rm -rf "$BUILD/binutils-build"; mkdir -p "$BUILD/binutils-build"
    cd "$BUILD/binutils-build"
    CFLAGS="$HCF" "$BUILD/$BINUTILS_VER/configure" --target=mipsel-linux --prefix="$INSTALL" \
        --disable-nls --disable-werror
    make CFLAGS="$HCF" -j"$JOBS"
    make install
}

# ------------------------------------------------------- stage 2: gcc bootstrap
s2_gcc_boot() {
    export PATH="$INSTALL/bin:$PATH"
    cd "$BUILD"
    rm -rf "$BUILD/gcc-build"; mkdir -p "$BUILD/gcc-build"
    cd "$BUILD/gcc-build"
    CFLAGS="$HCF" "$BUILD/$GCC_VER-boot/configure" --target=mipsel-linux \
        --host=x86_64-pc-linux-gnu --prefix="$INSTALL" \
        --disable-shared --disable-threads --disable-multilib \
        --enable-languages=c
    make CFLAGS="$HCF" -j"$JOBS" all-gcc
    make install-gcc
}

# --------------------------------------------------------------- stage 3: glibc
s3_glibc() {
    export PATH="$INSTALL/bin:$PATH"
    export CC="mipsel-linux-gcc"
    export AR="mipsel-linux-ar"
    export RANLIB="mipsel-linux-ranlib"
    # guide exports these as env; autoconf only honors them via cache file:
    cd "$BUILD"
    # Patch glibc-2.3.6 configure: its make version check only accepts 3.79/3.8x
    # and rejects GNU make 4.x ("too old"). Host-side build fix only; does not
    # affect target code. Idempotent.
    if ! grep -q '3.79\* | 3.\[89\]\* | \[4-9\]\*' "$GLIBC_VER/configure"; then
        sed -i 's/^    3\.79\* | 3\.\[89\]\*)/    3.79* | 3.[89]* | [4-9]*)/' "$GLIBC_VER/configure"
        grep -q '3.79\* | 3.\[89\]\* | \[4-9\]\*' "$GLIBC_VER/configure" || {
            echo "glibc configure make-version patch failed"; exit 1; }
    fi
    rm -rf "$BUILD/glibc-build"; mkdir -p "$BUILD/glibc-build"
    cd "$BUILD/glibc-build"
    cat > config.cache <<EOF
libc_cv_forced_unwind=yes
libc_cv_c_cleanup=yes
EOF
    export libc_cv_forced_unwind=yes libc_cv_c_cleanup=yes
    "$BUILD/$GLIBC_VER/configure" \
        --host=mips-linux \
        --build=x86_64-pc-linux-gnu \
        --enable-add-ons \
        --enable-shared \
        --with-cpu=mips32 \
        --prefix=/usr \
        --with-headers="$HDRS" \
        --cache-file=config.cache
    make CFLAGS="-O2" -j"$JOBS"
    # install into staging root, then lay out the sysroot like the guide does
    rm -rf "$BUILD/glibc-inst"; mkdir -p "$BUILD/glibc-inst"
    make install_root="$BUILD/glibc-inst" install
    cd "$BUILD/glibc-inst"
    tar zcf "$BUILD/glibc-build/glibc-lib.tgz" lib
    ( cd "$INSTALL" && tar zxf "$BUILD/glibc-build/glibc-lib.tgz" )
    ( cd "$BUILD/glibc-inst/usr" && tar cfz "$BUILD/glibc-build/glibc-usr.tgz" . )
    ( cd "$INSTALL/mipsel-linux" && tar xzf "$BUILD/glibc-build/glibc-usr.tgz" \
        && tar xfz "$BUILD/glibc-build/glibc-lib.tgz" )
    # kernel headers into the sysroot include (guide copies these dirs verbatim)
    ( cd "$HDRS" && cp -afr asm asm-mips asm-generic linux mtd scsi sound \
        "$INSTALL/mipsel-linux/include/" )
    # fix the libc.so / libpthread.so linker scripts (guide sed step)
    sed -i -e 's,/usr/lib/,,g' -e 's,/lib/,,g' \
        "$INSTALL/mipsel-linux/lib/libpthread.so" "$INSTALL/mipsel-linux/lib/libc.so"
    # localedata overrides from the guide are unavailable; skipped (README)
}

# ----------------------------------------------------------- stage 4: final gcc
s4_gcc_final() {
    export PATH="$INSTALL/bin:$PATH"
    export CC="gcc"
    cd "$BUILD"
    rm -rf "$BUILD/gcc-build-final"; mkdir -p "$BUILD/gcc-build-final"
    cd "$BUILD/gcc-build-final"
    CFLAGS="$HCF" CXXFLAGS="$HXXF" "$BUILD/$GCC_VER-final/configure" --target=mipsel-linux \
        --host=x86_64-pc-linux-gnu --prefix="$INSTALL" \
        --disable-multilib --enable-shared --enable-languages=c,c++ \
        --with-headers="$INSTALL/mipsel-linux/include"
    make CFLAGS="$HCF" CXXFLAGS="$HXXF" -j"$JOBS"
    make install
}

# ------------------------------------------------------- stage 5: post-install
s5_fixups() {
    # guide: remove sys-include
    rm -rf "$INSTALL/mipsel-linux/sys-include"
    # guide: fix .so symlinks (recreate canonical links)
    cd "$INSTALL/mipsel-linux/lib"
    for l in libanl libBrokenLocale libcrypt libdl libm libnsl libnss_compat \
             libnss_dns libnss_files libnss_hesiod libnss_nis libpthread \
             libresolv librt libutil; do
        [ -e "$l.so" ] && continue
        tgt="$(ls $l.so.* 2>/dev/null | grep -E '\.[0-9]+$' | sort -V | tail -1 || true)"
        [ -n "$tgt" ] && ln -s "$tgt" "$l.so" && echo "linked $l.so -> $tgt"
    done
    true
}

# ---------------------------------------------------------- stage 6: verify
s6_verify() {
    local QROOT="$WS/np1501/fullrootfs"
    "$INSTALL/bin/mipsel-linux-gcc" -v 2>&1 | tail -3
    "$INSTALL/bin/mipsel-linux-g++" --version | head -1
    "$INSTALL/mipsel-linux/bin/as" --version | head -1
    "$INSTALL/mipsel-linux/bin/ld" --version | head -1
    cat > /tmp/_v412.c <<'EOF'
#include <stdio.h>
int main(void){ printf("c-ok\n"); return 0; }
EOF
    cat > /tmp/_v412.cpp <<'EOF'
#include <string>
#include <cstdio>
int main(){ std::string s("cpp-ok"); printf("%s\n", s.c_str()); return 0; }
EOF
    "$INSTALL/bin/mipsel-linux-gcc"   -O2 /tmp/_v412.c   -o /tmp/_v412
    "$INSTALL/bin/mipsel-linux-g++" -O2 /tmp/_v412.cpp -o /tmp/_v412pp
    file /tmp/_v412 /tmp/_v412pp | grep -c MIPS
    qemu-mipsel -L "$QROOT" /tmp/_v412
    qemu-mipsel -L "$QROOT" /tmp/_v412pp
    # default-ISA sanity: must match the prebuilt toolchain's MIPS1 default
    "$INSTALL/bin/mipsel-linux-gcc" -dM -E - </dev/null | grep _MIPS_ISA
    "$WS/mipseltools-gcc412-lnx26/bin/mipsel-linux-gcc" -dM -E - </dev/null | grep _MIPS_ISA
}

case "${1:-all}" in
    all)
        stage 0 s0_unpack
        stage 1 s1_binutils
        stage 2 s2_gcc_boot
        stage 3 s3_glibc
        stage 4 s4_gcc_final
        stage 5 s5_fixups
        stage 6 s6_verify
        ;;
    *)
        for n in "$@"; do
            case "$n" in
                0) stage 0 s0_unpack ;;
                1) stage 1 s1_binutils ;;
                2) stage 2 s2_gcc_boot ;;
                3) stage 3 s3_glibc ;;
                4) stage 4 s4_gcc_final ;;
                5) stage 5 s5_fixups ;;
                6) stage 6 s6_verify ;;
                *) echo "unknown stage $n"; exit 2 ;;
            esac
        done
        ;;
esac
echo "ALL DONE"
