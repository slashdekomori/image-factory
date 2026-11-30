# image-factory

Builds custom **qcow2 VM images** with [Packer](https://developer.hashicorp.com/packer) and QEMU/KVM.

Each image starts from a stock distro (a cloud image or a fresh ISO install), then bakes in a
small set of quality-of-life packages, a custom `/etc/issue`, and cloud-init support. The
result is a bootable "golden image" you can start directly with QEMU or import into a
hypervisor.

Images are built on a self-hosted GitHub Actions runner, kept under `/srv/images` with
dated releases, and published to GitHub Container Registry (ghcr.io) as OCI artifacts.

## Images

| Image | Base | What it adds |
| --- | --- | --- |
| `debian-13-wired` | Debian 13 (trixie) generic cloud image | `tmux`, `vim`, `btop`, `curl`, `fastfetch`, `qemu-guest-agent`, custom `/etc/issue`, build-user cleanup |
| `redos-8-cloud` | RedOS 8 Everything DVD (kickstart install) | cloud-init, `qemu-guest-agent`, key-only SSH, minimal packages |
| `redos-8-wired` | `redos-8-cloud` (pulled from ghcr.io) | `tmux`, `vim-enhanced`, `btop`, `curl`, `fastfetch`, custom `/etc/issue`, build-user cleanup |

All images are cleaned before publishing: package caches removed, `machine-id` and SSH host
keys reset, cloud-init reset, and the temporary `packer` build user deleted. Login on first
boot is therefore configured by the cloud-init seed **you** attach, not by the image itself.

Each image also carries `/etc/image-metadata.json` inside the guest, and the published
artifact comes with a `<name>.qcow2.meta.json` sidecar containing the description, build
time, git commit, Packer version, SHA-256 and virtual size.

## Downloading an image

Images are published to GitHub Container Registry with [ORAS](https://oras.land/). Install it
first:

```bash
# with Go
go install oras.land/oras/cmd/oras@latest

# or download a release binary
VERSION=$(curl -fsSL https://api.github.com/repos/oras-project/oras/releases/latest \
  | jq -r .tag_name)
curl -fsSL -o oras.tar.gz \
  "https://github.com/oras-project/oras/releases/download/${VERSION}/oras_${VERSION#v}_linux_amd64.tar.gz"
tar -xzf oras.tar.gz oras && sudo install -m 0755 oras /usr/local/bin/oras
```

Then pull the image (and its metadata sidecar) into the current directory:

```bash
oras pull ghcr.io/slashdekomori/debian-13-wired:latest
# -> debian-13-wired.qcow2
# -> debian-13-wired.qcow2.meta.json
```

```bash
echo "$GITHUB_TOKEN" | oras login ghcr.io -u <your-user> --password-stdin
```

Verify the checksum from the sidecar:

```bash
sha256sum -c <(jq -r '"\(.sha256)  debian-13-wired.qcow2"' debian-13-wired.qcow2.meta.json)
```

## Running an image

The images have no usable login until cloud-init provisions one, so create a seed ISO
first:

```bash
cat > user-data <<'EOF'
#cloud-config
users:
  - name: admin
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    ssh_authorized_keys:
      - ssh-ed25519 AAAA...your-key... you@host
EOF

cat > meta-data <<'EOF'
instance-id: iid-local01
local-hostname: myvm
EOF

genisoimage -output seed.iso -volid cidata -joliet -rock user-data meta-data
```

Optionally resize the disk before the first boot (cloud-init grows the filesystem to fit):

```bash
qemu-img resize debian-13-wired.qcow2 +10G
```

Boot it:

```bash
qemu-system-x86_64 \
  -enable-kvm -m 2048 -smp 2 \
  -drive file=debian-13-wired.qcow2,if=virtio \
  -drive file=seed.iso,media=cdrom \
  -nic user,model=virtio-net-pci,hostfwd=tcp::2222-:22 \
  -nographic
```

Then connect with `ssh admin@localhost -p 2222` using the key from `user-data` (the images
ship no default account), or log in on the serial console.

## Building locally

Requirements: Linux with KVM (`/dev/kvm`), `packer`, `qemu-img`, `qemu-system-x86_64`,
`virt-customize` (libguestfs), `xorriso`/`genisoimage`, `jq`. `scripts/setup-runner.sh`
installs all of it on Debian 13:

```bash
sudo ./scripts/setup-runner.sh "$USER"
```

Build an image:

```bash
./scripts/validate-build.sh debian-13-wired
```

The artifact appears at `<image>/output/<image>.qcow2` together with its `.meta.json`.
Image-specific preparation (downloading the RedOS ISO, pulling the RedOS base image) runs
automatically from each directory's `pre-build.sh`.

Publish to the local image root (default `/srv/images`, override with `IMAGE_ROOT`):

```bash
./scripts/publish.sh debian-13-wired debian-13-wired/output/debian-13-wired.qcow2
```

Publish to ghcr.io (needs `oras login ghcr.io` and `GITHUB_REPOSITORY_OWNER`):

```bash
GITHUB_REPOSITORY_OWNER=slashdekomori \
  ./scripts/github-publish.sh debian-13-wired
```

### CI

`.github/workflows/build.yaml` runs on a self-hosted runner via **workflow_dispatch** and
lets you build `all`, `debian-13-wired`, `redos-8-cloud`, or `redos-8-wired`. Builds run one
at a time; `redos-8-wired` depends on `redos-8-cloud` already being in ghcr.io. Each build
is validated, published under `/srv/images`, and pushed to ghcr.io.

## Repository layout

```
debian-13-wired/     Packer template + cloud-init seed for Debian 13
redos-8-cloud/       Packer template, kickstart (http/ks.cfg), ISO downloader
redos-8-wired/       Packer template layered on the redos-8-cloud image
  main.pkr.hcl       build definition
  DESCRIPTION        text baked into the image metadata
  pre-build.sh       optional hook run before Packer
  files/issue        custom /etc/issue
  cloud-init/        seed attached as a "cidata" CD during build
  scripts/           in-guest helper scripts
scripts/             host-side build, publish and runner setup scripts
```

## Notes

- `packer_key` / `packer_key.pub` in `redos-8-wired/` are only used to reach the VM during
  the build. The `packer` account they belong to is deleted at the end, so they grant no
  access to the finished image; treat them as disposable anyway.
- `redos-8-cloud` disables password SSH entirely, so the cloud-init seed must include an
  `ssh_authorized_keys` entry to log in. The Debian image allows password auth, but has no
  default account either.
- Images are compressed (`qemu-img convert -c`) and use `discard=unmap`, so `fstrim` inside
  the guest actually frees space in the qcow2.
