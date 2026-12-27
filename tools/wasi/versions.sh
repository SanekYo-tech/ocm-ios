# Pinned source releases for tools/wasi (sourced by build scripts).
#
# SHA-256 values were computed from the downloaded tarball and, where the
# publisher provides one, cross-checked against it:
#   busybox:  busybox.net publishes <file>.sha256 (matches)
#   openssl:  GitHub release asset <file>.sha256 (matches)
#   xz:       GitHub release asset digest (matches)
#   bzip2:    matches the widely published value for bzip2-1..0.8.tar.gz
#   GNU, Info-ZIP: computed from the https download (no publisher checksum).
#
# URLs: ftp.gnu.org is the canonical host for GNU tarballs; mirrors are tried
# in order because ftp.gnu.org is not reachable from every network. The
# checksum makes the choice of mirror irrelevant.
#
# fmt: name|version|tarball|sha256|url1|url2|...

busybox|1.38.0|busybox-1.38.0.tar.bz2|34f9ea6ff8636f2c9241153b9114eefa9e65674a45318ae1ef95bb5f31c53bb2|https://busybox.net/downloads/busybox-1.38.0.tar.bz2
coreutils|9.13|coreutils-9.13.tar.xz|10eecd69e248a3c78c8103acbedb28eaa40e8d411f0f2bc779ba1c016daa78f9|https://ftp.gnu.org/gnu/coreutils/coreutils-9.13.tar.xz|https://ftpmirror.gnu.org/gnu/coreutils/coreutils-9.13.tar.xz|https://mirrors.kernel.org/gnu/coreutils/coreutils-9.13.tar.xz
findutils|4.11.0|findutils-4.11.0.tar.xz|bfd19cb06cc71f3352d567e90284d8cdac02ac89774bbeadf0b533b0c11432fd|https://ftp.gnu.org/gnu/findutils/findutils-4.11.0.tar.xz|https://ftpmirror.gnu.org/gnu/findutils/findutils-4.11.0.tar.xz|https://mirrors.kernel.org/gnu/findutils/findutils-4.11.0.tar.xz
grep|3.12|grep-3.12.tar.xz|2649b27c0e90e632eadcd757be06c6e9a4f48d941de51e7c0f83ff76408a07b9|https://ftp.gnu.org/gnu/grep/grep-3.12.tar.xz|https://ftpmirror.gnu.org/gnu/grep/grep-3.12.tar.xz|https://mirrors.kernel.org/gnu/grep/grep-3.12.tar.xz
sed|4.10|sed-4.10.tar.xz|b8e72182b2ec96a3574e2998c47b7aaa64cc20ce000d8e9ac313cc07cecf28c7|https://ftp.gnu.org/gnu/sed/sed-4.10.tar.xz|https://ftpmirror.gnu.org/gnu/sed/sed-4.10.tar.xz|https://mirrors.kernel.org/gnu/sed/sed-4.10.tar.xz
diffutils|3.12|diffutils-3.12.tar.xz|7c8b7f9fc8609141fdea9cece85249d308624391ff61dedaf528fcb337727dfd|https://ftp.gnu.org/gnu/diffutils/diffutils-3.12.tar.xz|https://ftpmirror.gnu.org/gnu/diffutils/diffutils-3.12.tar.xz|https://mirrors.kernel.org/gnu/diffutils/diffutils-3.12.tar.xz
gawk|5.4.2|gawk-5.4.2.tar.xz|b95e4909533b5f988c6b5e5539b3b3ddf76e7d7df02ca2e5b5b7d6f62db78e6a|https://ftp.gnu.org/gnu/gawk/gawk-5.4.2.tar.xz|https://ftpmirror.gnu.org/gnu/gawk/gawk-5.4.2.tar.xz|https://mirrors.kernel.org/gnu/gawk/gawk-5.4.2.tar.xz
tar|1.35|tar-1.35.tar.xz|4d62ff37342ec7aed748535323930c7cf94acf71c3591882b26a7ea50f3edc16|https://ftp.gnu.org/gnu/tar/tar-1.35.tar.xz|https://ftpmirror.gnu.org/gnu/tar/tar-1.35.tar.xz|https://mirrors.kernel.org/gnu/tar/tar-1.35.tar.xz
gzip|1.15|gzip-1.15.tar.xz|9aa0cc780dec156b8282844833b342ab7cb08c25d2cd9a1869cdd0df31deff48|https://ftp.gnu.org/gnu/gzip/gzip-1.15.tar.xz|https://ftpmirror.gnu.org/gnu/gzip/gzip-1.15.tar.xz|https://mirrors.kernel.org/gnu/gzip/gzip-1.15.tar.xz
patch|2.8.1|patch-2.8.1.tar.xz|3240c7959c5347c8ed347e3c4201c0337bf4240d5cf09d68889e58eeaba30e17|https://ftp.gnu.org/gnu/patch/patch-2.8.1.tar.xz|https://ftpmirror.gnu.org/gnu/patch/patch-2.8.1.tar.xz|https://mirrors.kernel.org/gnu/patch/patch-2.8.1.tar.xz
bzip2|1.0.8|bzip2-1.0.8.tar.gz|ab5a03176ee106d3f0fa90e381da478ddae405918153cca248e682cd0c4a2269|https://sourceware.org/pub/bzip2/bzip2-1.0.8.tar.gz|https://deb.debian.org/debian/pool/main/b/bzip2/bzip2_1.0.8.orig.tar.gz
xz|5.8.5|xz-5.8.5.tar.xz|753b33d20371fc0765e202763ef7771000b255fcb0b73951cf8c2baa86be47d2|https://github.com/tukaani-project/xz/releases/download/v5.8.5/xz-5.8.5.tar.xz|https://tukaani.org/xz/xz-5.8.5.tar.xz
zip|3.0|zip30.tar.gz|f0e8bb1f9b7eb0b01285495a2699df3a4b766784c1765a8f1aeedf63c0806369|https://downloads.sourceforge.net/infozip/zip30.tar.gz
unzip|6.0|unzip60.tar.gz|036d96991646d0449ed0aa952e4fbe21b476ce994abc276e49d30e686708bd37|https://downloads.sourceforge.net/infozip/unzip60.tar.gz
openssl|3.5.10|openssl-3.5.10.tar.gz|809c73022dfbda5dc7c6c6908cb838d59cbbace61c02f4e6b5cbf0b3c456ca03|https://github.com/openssl/openssl/releases/download/openssl-3.5.10/openssl-3.5.10.tar.gz|https://www.openssl.org/source/openssl-3.5.10.tar.gz
