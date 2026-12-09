#!/usr/bin/env bash
# Download the RedOS install ISO (once) and verify its checksum.
#
# The ISO lives in a cache directory OUTSIDE the repository checkout, because
# actions/checkout runs `git clean -ffdx` on every job and wipes ignored files
# such as iso/. iso/ only holds symlinks into the cache, which is all Packer needs.
#
# Cache location: $ISO_CACHE_DIR, default ~/.cache/image-factory/iso
set -euo pipefail

readonly ISO=redos-8-20260716.0-Everything-x86_64-DVD1.iso
readonly BASE_URL=https://files.red-soft.ru/redos/8.0/x86_64/iso
readonly CACHE=${ISO_CACHE_DIR:-${XDG_CACHE_HOME:-$HOME/.cache}/image-factory/iso}

cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
mkdir -p "$CACHE" iso

fetch() { # fetch <file>: download to .part, rename only when complete
    curl -k -fL --retry 5 --retry-delay 5 --retry-all-errors --retry-connrefused -o "$CACHE/$1.part" "$BASE_URL/$1"
    mv -f "$CACHE/$1.part" "$CACHE/$1"
}

verify() { (cd "$CACHE" && md5sum -c --status "$ISO.MD5SUM"); }

[[ -f $CACHE/$ISO.MD5SUM ]] || fetch "$ISO.MD5SUM"
[[ -f $CACHE/$ISO ]] || fetch "$ISO"

# A partial or corrupted cache would otherwise fail every build.
if ! verify; then
    echo "cached ISO failed checksum; downloading again" >&2
    rm -f "$CACHE/$ISO" "$CACHE/$ISO.MD5SUM"
    fetch "$ISO.MD5SUM"
    fetch "$ISO"
    verify
fi
echo "ISO OK: $CACHE/$ISO"

# Expose to the Packer template under iso/ (path the template expects).
ln -sf "$CACHE/$ISO" "iso/$ISO"
ln -sf "$CACHE/$ISO.MD5SUM" "iso/$ISO.MD5SUM"
