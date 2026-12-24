# tc412 — native x86_64 rebuild of the Ingenic mipsel-linux gcc-4.1.2 toolchain

Rebuild of the vendor toolchain used for the np1501 (Noah) firmware, per the user's
request: a **native x86_64-hosted** cross compiler `mipsel-linux-gcc (GCC) 4.1.2`
with matching binutils 2.17 and glibc 2.3.6.

## Why this toolchain

The np1501 vendor binaries (opt/QtPalmtop, opt/qt-2.3.10) carry
`.comment` = `GCC: (GNU) 4.1.2` and DWARF producers `GNU AS 2.17`; the runtime
glibc in the rootfs is 2.3.6. The prebuilt Ingenic package
`mipseltools-gcc412-lnx26` (workspace `../mipseltools-gcc412-lnx26/`, from
OpenNoah/mipseltools-gcc412-lnx26 on GitHub) is that exact toolchain, but its
host binaries are 32-bit i386 (2008). See `00-fix-prebuilt-toolchain.sh` for
how it was made runnable on this host (it stays the ground truth for A/B
verification of the native rebuild).

## Sources & provenance (all sha1-verified)

| file | origin | sha1 (see ../sha1sum.log for the verified ones) |
|---|---|---|
| `src/binutils-2.17.tar.bz2` | mirrors.kernel.org/gnu/binutils | (vanilla GNU) |
| `src/gcc-4.1.2.tar.bz2` | mirrors.kernel.org/gnu/gcc | (vanilla GNU) |
| `src/glibc-2.3.6.tar.gz` | mirrors.kernel.org/gnu/glibc | (vanilla GNU) |
| `src/glibc-ports-2.3.6.tar.bz2` | mirrors.kernel.org/gnu/glibc | (vanilla GNU) |
| `src/glibc-linuxthreads-2.3.6.tar.gz` | mirrors.kernel.org/gnu/glibc | (vanilla GNU) |
| `ingenic/jz-crosstools-src.tar.bz2` | backup of ftp.ingenic.cn, from noah-repo (Ingenic toolchain source bundle: patches + build-mips-cross-tools.sh for the glibc-2.6.1 variant) | 9ac98bf5eadcf8b4beab511ddf4f49d93ea9edb3 |
| `ingenic/mid-src.tgz` | backup of ftp.ingenic.cn, from noah-repo (Ingenic "mid" sources: gcc-4.1.2 patches, glibc-2.3.6 + crosstool patches, linux-kernel-headers) | 7d292a33b19a3a89457af7dc815986db5c2ede70 |
| `ingenic/mips_toolchain_guide_EN.pdf` | backup of ftp.ingenic.cn, from noah-repo (Ingenic "mips_toolchain_guide", 2010-03-04) — **the authoritative build recipe for mipseltools-gcc412-lnx26 (gcc 4.1.2 + glibc 2.3.6 + binutils 2.17)** | 3659c3008ca1b00a60e6124b4db49be129652804 |
| `ingenic/linux-2.6.24.3*.tar.bz2/.patch.gz` | backup of ftp.ingenic.cn, from noah-repo (kernel + jz patches) | see ../sha1sum.log |
| `ingenic/jpeg-6b-idctmxu-jz4740-080422.tgz`, `ingenic/tslib-jz.tar.gz`, `ingenic/root-jz-20100304.tar.bz2`, `ingenic/qt-embedded-2.3.5.tgz`, `ingenic/qtopia-*`, `ingenic/tmake-1.13.tar.gz` | backup of ftp.ingenic.cn, from noah-repo (reference material for later stages) | see ../sha1sum.log |

Source: backup of ftp.ingenic.cn, from noah-repo (`fetch-ingenic.sh` copies the files;
`../sha1sum.log` lists verified checksums).

## Build recipe (from the guide, `guide.txt` lines ~150-300)

The guide's script (jlwei paths) builds, in order:

1. **binutils-2.17**: `configure --target=mipsel-linux --prefix=$INSTALL`
   + `make CFLAGS="-O2"`.
2. **gcc bootstrap (C only)**: libiberty `strsignal.c` sed fix
   (`s/#ifndef HAVE_PSIGNAL/#if 0/`);
   `configure --target=mipsel-linux --host=<host> --prefix=$INSTALL
   --disable-shared --disable-threads --disable-multilib --enable-languages=c`
   + `make CFLAGS="-O2" all-gcc` + `make install-gcc`.
3. **glibc-2.3.6**: + glibc-ports-2.3.6 (→ `ports/`) + glibc-linuxthreads-2.3.6;
   Ingenic's `glibc-2.3.6-jz.patch` (**NOT in any available bundle — skipped,
   A/B-verify the resulting libc instead**); `rm -rf nptl nptl_db`;
   cache vars `libc_cv_forced_unwind=yes`, `libc_cv_c_cleanup=yes`;
   `CC=mipsel-linux-gcc configure --host=mips-linux --build=<host>
   --enable-add-ons --enable-shared --with-cpu=mips32 --prefix=/usr
   --with-headers=$LINUX_HEADERS` (linux-headers-2.6.24.3) + `make CFLAGS="-O2"`;
   install to sysroot; copy `{asm,asm-mips,asm-generic,linux,mtd,scsi,sound}`
   kernel headers into `$INSTALL/mipsel-linux/include`; sed-fix the
   `libc.so`/`libpthread.so` linker scripts (strip `/usr/lib/` and `/lib/`).
4. **gcc final (c,c++)**: fresh gcc-4.1.2 + strsignal fix +
   `gcc-4.1_bug27067.patch` (in both Ingenic bundles);
   `configure --target=mipsel-linux --host=<host> --prefix=$INSTALL
   --disable-multilib --enable-shared --enable-languages=c,c++
   --with-headers=$INSTALL/mipsel-linux/include` + `make CFLAGS="-O2"`.
   (Matches the prebuilt driver's recorded configure line exactly, modulo
   prefix/host.) Then `rm -rf $INSTALL/mipsel-linux/sys-include` + symlink fixups.

Deviations forced by the 2026 host (all build-host-side only; target codegen
must be verified by A/B against the prebuilt toolchain):

- `--host`/`--build` = `x86_64-pc-linux-gnu` (native 64-bit; the guide used
  i686 which would need 32-bit host libs — unavailable without sudo).
- Host gcc 14 compiles 2006-2003-era sources: host CFLAGS get
  `-std=gnu89 -fpermissive -U_FORTIFY_SOURCE -w` on top of `-O2` where the
  vanilla build fails (gcc 14 turns implicit-int/implicit-function-declaration/
  int-conversion into errors; `-fpermissive` downgrades them back).
- `glibc-2.3.6-jz.patch` and the `localedata-Makefile/SUPPORTED` overrides are
  unavailable; skipped (localedata not needed for bit-exact app builds).
- glibc-2.3.6 `configure` patched to accept GNU make 4.x in its version check
  (2003-era check only whitelists 3.79/3.8x; host-side build fix only).
- gdb-6.0 from the guide: skipped (not needed).

## Verification plan

1. `mipsel-linux-gcc -v` configure line matches the guide.
2. Compile+run hello world (C and C++) under `qemu-mipsel -L <np1501 rootfs>`.
3. **A/B**: compile a corpus (Qt 2.3.10 sources first) with the prebuilt
   (patched) toolchain and with the native rebuild; `.o` files must be
   byte-identical.
4. Compare rebuilt glibc `libc.so` `.text` against the prebuilt sysroot's
   (and note the vendor rootfs libc differs from prebuilt by 16 bytes in
   `.text` — vendor rebuilt glibc themselves; their crt objects/libc_nonshared.a
   from the rootfs `/usr/lib` are the ground-truth link inputs anyway).

## Layout

- `src/` — vanilla tarballs (git-ignored)
- `ingenic/`, `ingenic-x/`, `mid-x/` — copied files + extractions (git-ignored)
- `build/` — out-of-tree build dirs (git-ignored)
- `install/` — final toolchain prefix `$INSTALL` (git-ignored)
- `logs/` — per-stage build logs (git-ignored except summaries)
- tracked: this README, `build-tc412.sh`, `00-fix-prebuilt-toolchain.sh`,
  `fetch-ingenic.sh`, verification scripts, notes
