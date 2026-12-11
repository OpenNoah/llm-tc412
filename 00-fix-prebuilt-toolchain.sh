#!/bin/bash
# 00-fix-prebuilt-toolchain.sh
#
# Makes the prebuilt 32-bit Ingenic toolchain (workspace ../mipseltools-gcc412-lnx26,
# i386 host binaries from 2008) run natively on this x86_64 Debian 13 host WITHOUT
# sudo, by:
#   1. Downloading Debian i386 libc6 + libgcc-s1 .debs and extracting them into
#      build/host-i386/sysroot (host-side runtime for the old i386 binaries).
#   2. patchelf-ing PT_INTERP + DT_RUNPATH of every i386 host binary in the
#      toolchain (bin/*, libexec/gcc/mipsel-linux/4.1.2/*, mipsel-linux/bin/*)
#      to point at the local loader/libraries.
#
# The kernel has CONFIG_IA32_EMULATION=y, so patched i386 binaries run natively
# (no qemu needed). Pristine originals of the modified files are backed up to
# build/toolchain-hostbin-backup.tar before patching.
#
# NOTE: this only changes the *host* binaries of the prebuilt toolchain; target
# codegen is untouched. It is kept as the ground-truth reference for A/B
# verification of the native rebuild (see README.md).
set -eu
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"   # workspace root (noah-re)
TC="$ROOT/mipseltools-gcc412-lnx26"
HOSTDIR="$ROOT/build/host-i386"
PATCHelf="$HOME/.local/bin/patchelf"

[ -x "$PATCHelf" ] || PATCHelf="$(command -v patchelf)"

# --- 1. host sysroot (idempotent) -------------------------------------------
if [ ! -e "$HOSTDIR/sysroot/usr/lib/i386-linux-gnu/libc.so.6" ]; then
    mkdir -p "$HOSTDIR"
    cd "$HOSTDIR"
    [ -f Packages.gz ] || wget -q http://deb.debian.org/debian/dists/trixie/main/binary-i386/Packages.gz
    wget -nc -q http://deb.debian.org/debian/pool/main/g/glibc/libc6_2.41-12+deb13u5_i386.deb
    wget -nc -q http://deb.debian.org/debian/pool/main/g/gcc-14/libgcc-s1_14.2.0-19_i386.deb
    for f in *.deb; do dpkg-deb -x "$f" sysroot; done
    ln -sfn usr/lib sysroot/lib
fi
SYSLIB="$HOSTDIR/sysroot/usr/lib/i386-linux-gnu"
LD="$SYSLIB/ld-linux.so.2"

# --- 2. backup + patch (idempotent: only patches binaries whose interp differs) ---
BACKUP="$ROOT/build/toolchain-hostbin-backup.tar"
if [ ! -f "$BACKUP" ]; then
    tar cf "$BACKUP" -C "$ROOT" mipseltools-gcc412-lnx26/bin mipseltools-gcc412-lnx26/libexec
    echo "backup written: $BACKUP"
fi

count=0
while IFS= read -r f; do
    cur="$(readelf -l "$f" 2>/dev/null | sed -ne 's/.*\[Requesting program interpreter: \(.*\)\]/\1/p')"
    [ "$cur" = "$LD" ] && continue
    "$PATCHelf" --set-interpreter "$LD" --set-rpath "$SYSLIB" "$f"
    count=$((count+1))
done < <(find "$TC/bin" "$TC/libexec" "$TC/mipsel-linux/bin" -type f -print0 2>/dev/null \
         | xargs -0 file 2>/dev/null | grep 'Intel i386' | cut -d: -f1 | sort -u)
echo "patched $count binaries (interp -> $LD)"

# --- 3. smoke test ------------------------------------------------------------
"$TC/bin/mipsel-linux-gcc" --version | head -1
echo 'int main(){return 0;}' > /tmp/_t412.c
"$TC/bin/mipsel-linux-gcc" /tmp/_t412.c -o /tmp/_t412.elf
file /tmp/_t412.elf | grep -q MIPS && echo "smoke test OK"
