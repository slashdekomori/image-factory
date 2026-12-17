#!/usr/bin/env bash
# Validate a built qcow2 image before publishing.
#
# Usage: validate.sh <build-dir | path/to/image.qcow2>
#
# For a build directory, the artifact is <build-dir>/output/<build-dir>.qcow2.
#
# Checks the finished image and its sidecar:
#   - /etc/machine-id is empty (or missing)
#   - no baked /etc/ssh/ssh_host_* keys remain
#   - /etc/hostname is not still packer-build
#   - /etc/image-metadata.json exists and is valid JSON
#   - <artifact>.meta.json exists and its sha256 matches the image
#
# Requires: virt-ls, virt-cat (libguestfs-tools), jq, sha256sum.

set -euo pipefail

readonly REPO_ROOT=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)
readonly GUEST_METADATA_PATH=/etc/image-metadata.json

usage() {
    echo "usage: $(basename "$0") <build-dir | path/to/image.qcow2>" >&2
    exit 64
}

fail() {
    echo "validation failed: $*" >&2
    exit 1
}

guest_ls() {
    LIBGUESTFS_BACKEND=direct virt-ls "$@"
}

guest_cat() {
    LIBGUESTFS_BACKEND=direct virt-cat "$@"
}

resolve_artifact() {
    local input=$1
    local build_dir

    if [[ -d $input ]]; then
        build_dir=$input
    elif [[ $input != /* && -d $REPO_ROOT/$input ]]; then
        build_dir=$REPO_ROOT/$input
    elif [[ -f $input ]]; then
        printf '%s\n' "$input"
        return
    else
        fail "no such build directory or image: $input"
    fi

    [[ $build_dir == /* ]] || build_dir=$REPO_ROOT/$build_dir
    printf '%s\n' "$build_dir/output/$(basename -- "$build_dir").qcow2"
}

check_image() {
    local artifact=$1
    local etc_entries machine_id host_keys hostname metadata

    etc_entries=$(guest_ls -a "$artifact" /etc) ||
        fail "could not inspect /etc in $artifact"

    if grep -qx 'machine-id' <<<"$etc_entries"; then
        machine_id=$(guest_cat -a "$artifact" /etc/machine-id) ||
            fail "could not read /etc/machine-id"
        [[ -z $machine_id ]] ||
            fail "/etc/machine-id is not empty: $machine_id"
    fi

    host_keys=$(guest_ls -a "$artifact" /etc/ssh 2>/dev/null |
        grep '^ssh_host_' || true)
    if [[ -n $host_keys ]]; then
        host_keys=$(tr '\n' ' ' <<<"$host_keys")
        fail "baked SSH host keys present: ${host_keys% }"
    fi

    if grep -qx 'hostname' <<<"$etc_entries"; then
        hostname=$(guest_cat -a "$artifact" /etc/hostname) ||
            fail "could not read /etc/hostname"
        [[ $hostname != 'packer-build' ]] ||
            fail "/etc/hostname is still packer-build"
    fi

    grep -qx 'image-metadata.json' <<<"$etc_entries" ||
        fail "$GUEST_METADATA_PATH is missing"
    metadata=$(guest_cat -a "$artifact" "$GUEST_METADATA_PATH") ||
        fail "could not read $GUEST_METADATA_PATH"
    jq -e 'type == "object" and (.name | type == "string") and (.built_at | type == "string")' \
        >/dev/null <<<"$metadata" ||
        fail "$GUEST_METADATA_PATH is not valid image metadata"
}

check_sidecar() {
    local artifact=$1
    local sidecar=$artifact.meta.json
    local actual_sha sidecar_sha

    [[ -f $sidecar ]] || fail "missing sidecar: $sidecar"
    jq -e . "$sidecar" >/dev/null || fail "invalid JSON in sidecar: $sidecar"

    sidecar_sha=$(jq -r '.sha256 // empty' "$sidecar")
    [[ -n $sidecar_sha ]] || fail "sidecar has no sha256: $sidecar"
    actual_sha=$(sha256sum "$artifact" | cut -d' ' -f1)
    [[ $sidecar_sha == "$actual_sha" ]] ||
        fail "sidecar sha256 mismatch (image is $actual_sha, sidecar says $sidecar_sha)"

    jq -e '.format == "qcow2" and (.virtual_size | type == "number")' \
        >/dev/null "$sidecar" ||
        fail "sidecar is missing format/virtual_size: $sidecar"
}

main() {
    (($# == 1)) || usage

    local artifact

    artifact=$(resolve_artifact "$1") || exit 1
    [[ -f $artifact ]] || fail "no such image: $artifact"

    check_image "$artifact"
    check_sidecar "$artifact"

    echo "validated $artifact"
}

main "$@"
