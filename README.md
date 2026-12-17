# image-factory

Builds custom **qcow2 VM images** with [Packer](https://developer.hashicorp.com/packer) and QEMU/KVM.

## Images

### debian-13-wired
- Takes Debian 13 (trixie) generic cloud image as base
- No user baked
- ssh hardening
	- key-only auth
	- no root auth
- Packages
	- `tmux` `git` `vim` `neovim` `btop` `curl` `fastfetch` `qemu-guest-agent` `tree`
	- `eza` `fzf` `starship` `zoxide` `bash-completion` `unzip` `yazi`
	- `docker-ce` `docker-ce-cli` `containerd.io` `docker-buildx-plugin` `docker-compose-plugin`
- Bash shell config in `/etc/skel`: eza aliases, fzf, zoxide, starship, yazi, history/completion
- /etc/issue, /etc/issue.net, /etc/motd

### redos-8-cloud
- Takes RED OS 8 (Everything DVD) as base, installed with kickstart
- No user baked
- ssh hardening
	- key-only auth
	- no root auth
- Packages
	- `cloud-init` `cloud-utils-growpart` `qemu-guest-agent`
- Cloud-init datasources: NoCloud, ConfigDrive
- Serial console (`ttyS0`) enabled

### redos-8-wired
- Takes `redos-8-cloud` as base
- No user baked
- ssh hardening
	- key-only auth
	- no root auth
- Packages
	- `tmux` `git` `vim-enhanced` `neovim` `btop` `curl` `fastfetch` `qemu-guest-agent` `tree`
	- `eza` `fzf` `starship` `zoxide` `bash-completion` `unzip` `yazi`
	- `docker-ce` `docker-ce-cli` `containerd` `docker-compose`
- Bash shell config in `/etc/skel`: eza aliases, fzf, zoxide, starship, yazi, history/completion
- /etc/issue, /etc/issue.net, /etc/motd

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

## Scripts

Everything in `scripts/` is plain bash, and the CI workflow calls exactly the same scripts
you can run by hand — there is no CI-only path. CI just supplies the `GITHUB_*` environment
variables for you.

| Script | What it does |
| --- | --- |
| `setup-runner.sh [user]` | Intended for selfhosted runner setup. Installs QEMU, libguestfs, Packer, ORAS and the rest, then adds `user` to the `kvm` group. Run once per machine as root. |
| `build.sh <build-dir>` | Runs the image's `pre-build.sh`, then `packer init`, `validate` and `build`, injects `/etc/image-metadata.json`, resets machine identity, recompresses the image, and writes the `.meta.json` sidecar. |
| `validate.sh <build-dir \| qcow2>` | Checks the finished image before publishing: `/etc/machine-id` empty or missing, no baked SSH host keys, neutral hostname, valid baked metadata, and a sidecar whose sha256 matches the image. |
| `publish.sh <image> <qcow2>` | Copies the image into a dated release under `/srv/images/<image>/` with `SHA256SUMS` and `manifest.json`, updates the `latest` symlink, and prunes to the 5 newest releases. |
| `github-publish.sh <image> [version]` | Pushes the qcow2 and sidecar to `ghcr.io/<owner>/<image>` with ORAS, tagging both `version` and `latest`. |

`publish.sh` reads `IMAGE_ROOT` (default `/srv/images`), `GITHUB_RUN_NUMBER` and `GITHUB_SHA`;
`github-publish.sh` reads `GITHUB_REPOSITORY_OWNER` (plus `GITHUB_REPOSITORY` and `GITHUB_SHA`
for annotations). CI sets these automatically; locally, export them or rely on the defaults.


## Building locally

Requirements: Linux with KVM (`/dev/kvm`), `packer`, `qemu-img`, `qemu-system-x86_64`,
`virt-customize`/`virt-ls`/`virt-cat` (libguestfs), `xorriso`/`genisoimage`, `jq`.
`scripts/setup-runner.sh` installs all of it on Debian 13:

```bash
sudo ./scripts/setup-runner.sh "$USER"
```

Build and validate an image:

```bash
./scripts/build.sh debian-13-wired
./scripts/validate.sh debian-13-wired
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
lets you build `all`, a single image, or several images separated by commas/spaces
(e.g. `debian-13-wired, redos-8-wired`). Builds run one at a time; `redos-8-wired` depends
on `redos-8-cloud` already being in ghcr.io. Each image is built, validated, published under
`/srv/images`, and pushed to ghcr.io.

## Notes

- All images are cleaned before publishing: package caches removed, `machine-id` and SSH host
  keys reset, hostname neutralized, cloud-init reset, and the temporary `packer` build user
  deleted. Login on first boot is therefore configured by the cloud-init seed **you** attach,
  not by the image itself. `build.sh` also re-clears the machine-id after injecting metadata
  with `virt-customize` (which otherwise bakes a random machine-id into an empty file), and
  `validate.sh` fails the build if a machine-id or SSH host keys are still present.
- `debian-13-wired` configures `systemd-networkd` with `ClientIdentifier=mac`, so DHCPv4
  leases are keyed by NIC MAC rather than the machine-id-derived DUID.
- `packer_key` / `packer_key.pub` in `redos-8-wired/` are only used to reach the VM during
  the build. The `packer` account they belong to is deleted at the end, so they grant no
  access to the finished image; treat them as disposable anyway.
- All images disable password SSH entirely (key-only), so the cloud-init seed must include
  an `ssh_authorized_keys` entry to log in.
- Images are compressed (`qemu-img convert -c`) and use `discard=unmap`, so `fstrim` inside
  the guest actually frees space in the qcow2.
