#!/usr/bin/env bash
set -euo pipefail

OUT_DIR="${1:-site}"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/debs"

cp debs/*.deb "$OUT_DIR/debs/"
cp index.html "$OUT_DIR/index.html"
[ -f CydiaIcon.png ] && cp CydiaIcon.png "$OUT_DIR/CydiaIcon.png"

(
  cd "$OUT_DIR"
  dpkg-scanpackages -m debs /dev/null > Packages
  gzip -9c Packages > Packages.gz
  bzip2 -9c Packages > Packages.bz2
)

apt-ftparchive \
  -o APT::FTPArchive::Release::Origin="Simon iPad Repo" \
  -o APT::FTPArchive::Release::Label="Simon iPad" \
  -o APT::FTPArchive::Release::Suite="stable" \
  -o APT::FTPArchive::Release::Version="1.0" \
  -o APT::FTPArchive::Release::Codename="ios" \
  -o APT::FTPArchive::Release::Architectures="iphoneos-arm" \
  -o APT::FTPArchive::Release::Components="main" \
  -o APT::FTPArchive::Release::Description="Simon iPad 32-bit Cydia Repository (iOS 8.4)" \
  release "$OUT_DIR" > "$OUT_DIR/Release.tmp"
mv "$OUT_DIR/Release.tmp" "$OUT_DIR/Release"

echo "Built Cydia repo in $OUT_DIR ($(ls -1 "$OUT_DIR/debs"/*.deb | wc -l) packages)"
