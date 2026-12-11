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
set -o pipefail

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
    # Run in a subshell that re-enables errexit: the `if` context would
    # otherwise suppress set -e inside the stage function (false-success bug).
    if ( set -e; "$@" ) > "$LOGS/stage$n.log" 2>&1; then
        touch "$mark"
        echo "== stage $n: OK (log: $LOGS/stage$n.log)"
    else
        local rc=$?
        echo "!! stage $n FAILED (rc=$rc) — see $LOGS/stage$n.log"
        tail -30 "$LOGS/stage$n.log"
        exit "$rc"
    fi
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

# --------------------------------------------- stage 2b: GNU make 3.82 (helper)
# glibc-2.3.6's manual/Makefile trips make>=4.3's fatal "mixed implicit and
# normal rules" check; Ingenic built with a 3.8x-era make. Build make-3.82
# natively (small, ~1 min) and use it for the glibc build.
s2b_make382() {
    cd "$BUILD"
    if [ ! -x "$BUILD/make382/bin/make" ]; then
        [ -f "$SRC/make-3.82.tar.gz" ] || wget -q "https://mirrors.kernel.org/gnu/make/make-3.82.tar.gz" -O "$SRC/make-3.82.tar.gz" \
            || wget -q "https://ftp.gnu.org/gnu/make/make-3.82.tar.gz" -O "$SRC/make-3.82.tar.gz"
        rm -rf make-3.82 make382-build
        tar xzf "$SRC/make-3.82.tar.gz"
        mkdir -p make382-build && cd make382-build
        ../make-3.82/configure --prefix="$BUILD/make382"
        # make-3.82's bundled glob.c references __alloca/__stat which modern
        # glibc no longer provides; redirect via -D (host-side helper only).
        make CFLAGS="-O2 -std=gnu89 -fpermissive -fcommon -w -D__alloca=__builtin_alloca -D__stat=stat" -j"$JOBS"
        make install
    fi
    [ -x "$BUILD/make382/bin/make" ] || { echo "make382 install missing"; exit 1; }
    # (version print omitted: `| head -1` + pipefail => SIGPIPE rc=141)
}

# --------------------------------------------------------------- stage 3: glibc
s3_glibc() {
    export PATH="$INSTALL/bin:$PATH"
    export CC="mipsel-linux-gcc"
    export AR="mipsel-linux-ar"
    export RANLIB="mipsel-linux-ranlib"
    # guide exports these as env; autoconf only honors them via cache file:
    cd "$BUILD"
    # Skip sprof/sln install: they need build-dir libdl.so.2 which has no rule
    # in this tree (profiling tools irrelevant for the sysroot). Idempotent.
    if ! grep -q 'JZ-TOOLCHAIN-REBUILD-SKIP-SPROF' "$GLIBC_VER/elf/Makefile"; then
        python3 - "$GLIBC_VER/elf/Makefile" <<'PYEOF'
import sys
p = sys.argv[1]; s = open(p).read()
old = "others\t\t= sprof sln\ninstall-bin\t= sprof\nothers-static   = sln\ninstall-rootsbin = sln\n"
new = ("# JZ-TOOLCHAIN-REBUILD-SKIP-SPROF: sprof/sln need build-dir libdl.so.2\n"
       "# (no rule in this tree); profiling tools are irrelevant for the sysroot.\n"
       "others\t\t=\ninstall-bin\t=\nothers-static   =\ninstall-rootsbin =\n")
assert old in s, "elf/Makefile sprof block not found"
open(p, 'w').write(s.replace(old, new))
print("patched elf/Makefile (skip sprof/sln)")
PYEOF
    fi
    # crosstool libgcc_eh patch (same family Ingenic's own glibc-2.6.1 script
    # applies): our bootstrap gcc (C-only, install-gcc) lacks libgcc_eh.a, so
    # iconv_prog fails to link -lgcc_eh. Removes the dependency.
    if ! grep -q 'libgcc_eh := $(libunwind)' "$GLIBC_VER/Makeconfig"; then
        patch -Np1 -d "$GLIBC_VER" -i "$ROOT/mid-x/develop/mid/sources/glibc/glibc-2.3.6-libgcc_eh-1.patch" \
            || { echo "libgcc_eh patch failed"; exit 1; }
    fi
    # Patch glibc-2.3.6 configure: its make version check only accepts 3.79/3.8x
    # and rejects GNU make 4.x ("too old"). Host-side build fix only; does not
    # affect target code. Idempotent.
    if ! grep -q '3.79\* | 3.\[89\]\* | \[4-9\]\*' "$GLIBC_VER/configure"; then
        sed -i 's/^    3\.79\* | 3\.\[89\]\*)/    3.79* | 3.[89]* | [4-9]*)/' "$GLIBC_VER/configure"
        grep -q '3.79\* | 3.\[89\]\* | \[4-9\]\*' "$GLIBC_VER/configure" || {
            echo "glibc configure make-version patch failed"; exit 1; }
    fi
    # Reconstructed "glibc-2.3.6-jz.patch" part 1: mips32 internal_syscall5/6/7
    # pass extra args (e.g. the 64-bit __LONG_LONG_PAIR halves) as "m" memory
    # operands + lw — gcc 4.1.2 rejects expressions like (offset >> 31) there
    # ("memory input N is not directly addressable"). The shipped Ingenic/vendor
    # libc code (disassembly of pwrite: subu/sw %6/sw %7/li/syscall/addiu with
    # no lw) proves they used register operands + direct sw instead. Patch the
    # macros accordingly so our rebuilt libc matches the shipped codegen.
    local SYSDEP="$GLIBC_VER/sysdeps/unix/sysv/linux/mips/mips32/sysdep.h"
    if ! grep -q 'RECONSTRUCTED-JZ-PATCH' "$SYSDEP"; then
        sed -i \
          -e '/"lw\\t\$2, %6\\n\\t"/d' \
          -e '/"lw\\t\$8, %7\\n\\t"/d' \
          -e '/"lw\\t\$9, %8\\n\\t"/d' \
          -e 's/"sw\\t\$2, 16(\$29)\\n\\t"/"sw\\t%6, 16($29)\\n\\t"/' \
          -e 's/"sw\\t\$8, 20(\$29)\\n\\t"/"sw\\t%7, 20($29)\\n\\t"/' \
          -e 's/"sw\\t\$9, 24(\$29)\\n\\t"/"sw\\t%8, 24($29)\\n\\t"/' \
          -e 's/"m" ((long)arg/"r" ((long)arg/g' \
          -e '1i /* RECONSTRUCTED-JZ-PATCH: mips32 syscall 5/6/7 extra args via "r" + direct sw */' \
          "$SYSDEP"
        grep -q 'RECONSTRUCTED-JZ-PATCH' "$SYSDEP" || { echo "sysdep.h patch failed"; exit 1; }
        if grep -q '"m" ((long)arg' "$SYSDEP"; then echo "sysdep.h: leftover m-constraints"; exit 1; fi
    fi
    # Patch csu/Makefile version-info.h rule: dash's echo interprets \n and
    # corrupts the generated C string literals (2008 build machines used bash,
    # whose echo passes them through). printf '%s\n' is shell-deterministic.
    if ! grep -q "printf '%s.n' .\\\\\"Available" "$GLIBC_VER/csu/Makefile"; then
        python3 - "$GLIBC_VER/csu/Makefile" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
old = 'echo "\\"Available extensions:\\\\n\\"";'
new = "printf '%s\\n' \"\\\"Available extensions:\\\\n\\\"\";"
assert old in s, "version-info echo line not found"
s = s.replace(old, new)
open(p, 'w').write(s)
print("patched csu/Makefile version-info echo -> printf")
PYEOF
        grep -q "Available extensions" "$GLIBC_VER/csu/Makefile" || exit 1
    fi
    # Reconstructed "glibc-2.3.6-jz.patch" part 2: sysdeps/mips/dl-machine.h
    # RESOLVE-tail functions use `static inline`, but they are designed to be
    # nested inside _dl_relocate_object (dl-reloc.c's second dynamic-link.h
    # include) — nested `static` is an invalid storage class for gcc 4.x.
    # i386/sh dl-machine.h use `auto inline void __attribute((always_inline))`
    # for exactly these functions; mirror that (ground-truth prebuilt gcc 4.1.2
    # rejects the vanilla form identically, proving Ingenic patched their tree).
    local DLM="$GLIBC_VER/sysdeps/mips/dl-machine.h"
    if ! grep -q 'RECONSTRUCTED-JZ-PATCH-2' "$DLM"; then
        python3 - "$DLM" <<'PYEOF'
import sys
p = sys.argv[1]
s = open(p).read()
assert 'RECONSTRUCTED-JZ-PATCH-2' not in s
subs = [
("""static inline void
#ifdef RTLD_BOOTSTRAP
  __attribute__ ((always_inline))
#endif
elf_machine_rel (""",
"""auto inline void /* RECONSTRUCTED-JZ-PATCH-2 */
__attribute ((always_inline))
elf_machine_rel ("""),
("""static inline void
elf_machine_rel_relative (""",
"""auto inline void /* RECONSTRUCTED-JZ-PATCH-2 */
__attribute ((always_inline))
elf_machine_rel_relative ("""),
("""static inline void
elf_machine_lazy_rel (""",
"""auto inline void /* RECONSTRUCTED-JZ-PATCH-2 */
__attribute ((always_inline))
elf_machine_lazy_rel ("""),
("""static inline void
elf_machine_got_rel (""",
"""auto inline void /* RECONSTRUCTED-JZ-PATCH-2 */
__attribute ((always_inline))
elf_machine_got_rel ("""),
("""static inline int
elf_machine_runtime_setup (""",
"""auto inline int /* RECONSTRUCTED-JZ-PATCH-2 */
__attribute ((always_inline))
elf_machine_runtime_setup ("""),
]
for old, new in subs:
    assert old in s, "dl-machine.h pattern not found: %r" % old[:60]
    s = s.replace(old, new)
open(p, 'w').write(s)
print("patched mips dl-machine.h RESOLVE tail (5 functions)")
PYEOF
    fi
    # Stub out manual/ (texinfo docs): both make 3.82 and 4.x refuse its
    # "mixed implicit and normal rules" (fatal), and the docs are not needed
    # for the sysroot. Still produce EMPTY per-subdir stamp files the
    # top-level/elf rules expect (elf/dl-allobjs.os needs manual/stamp.os;
    # stamp contents are object lists — manual has none). Rewritten
    # unconditionally (idempotent; an earlier @true-only stub may linger).
    cat > "$GLIBC_VER/manual/Makefile" <<'EOF'
# JZ-TOOLCHAIN-REBUILD-STUB: manual (texinfo docs) disabled — its rules are
# rejected by GNU make >= 3.81/4.x ("mixed implicit and normal rules") and the
# documentation is not needed for the cross sysroot. Emits empty stamp files.
# Build dir is ../glibc-build relative to this source dir (fixed layout).
.PHONY: all subdir_lib subdir_all subdir_install install clean distclean real-clean
all subdir_lib subdir_all subdir_install install clean distclean real-clean:
	@mkdir -p ../../glibc-build/manual; \
	for s in o os op oS oP; do : > ../../glibc-build/manual/stamp.$$s; done; \
	: > ../../glibc-build/manual/stubs
EOF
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
    # Serial build: glibc 2.3.6's makefiles race on `mkdir` under -j (and the
    # manual/ stub stamps interleave badly). Correctness > speed here.
    "$BUILD/make382/bin/make" CFLAGS="-O2"
    # install into staging root, then lay out the sysroot like the guide does
    rm -rf "$BUILD/glibc-inst"; mkdir -p "$BUILD/glibc-inst"
    "$BUILD/make382/bin/make" install_root="$BUILD/glibc-inst" install
    cd "$BUILD/glibc-inst"
    tar zcf "$BUILD/glibc-build/glibc-lib.tgz" lib
    ( cd "$INSTALL" && tar zxf "$BUILD/glibc-build/glibc-lib.tgz" )
    ( cd "$BUILD/glibc-inst/usr" && tar cfz "$BUILD/glibc-build/glibc-usr.tgz" . )
    ( cd "$INSTALL/mipsel-linux" && tar xzf "$BUILD/glibc-build/glibc-usr.tgz" \
        && tar xfz "$BUILD/glibc-build/glibc-lib.tgz" )
    # kernel headers into the sysroot include (guide copies these dirs
    # verbatim; the public bundle lacks asm-mips/scsi — copy what exists)
    ( cd "$HDRS" && for d in asm asm-mips asm-generic linux mtd scsi sound; do
        [ -e "$d" ] && cp -afr "$d" "$INSTALL/mipsel-linux/include/"; done )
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
        stage 2b s2b_make382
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
                2b) stage 2b s2b_make382 ;;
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
