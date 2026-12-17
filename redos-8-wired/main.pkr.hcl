packer {
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = ">= 1.1.0"
    }
  }
}

source "qemu" "redos" {
  # Base image: boot the cloud image directly, no ISO install
  iso_url          = "./image/redos-8-cloud.qcow2"
  iso_checksum     = "none"
  disk_image       = true
  use_backing_file = false # true = small overlay depending on the base file
  disk_size        = "20G" # grown at first boot by cloud-init growpart
  format           = "qcow2"

  # VM hardware (genericcloud kernel needs virtio)
  accelerator    = "kvm"
  cpus           = 2
  memory         = 2048
  disk_interface = "virtio"
  net_device     = "virtio-net"
  headless       = true # set false to watch the console

  # cloud-init seed, attached as a CD labelled "cidata"
  # (needs xorriso, genisoimage or mkisofs on the host)
  cd_label = "cidata"
  cd_files = [
    "cloud-init/user-data",
    "cloud-init/meta-data",
  ]

  # No boot_command needed: the image boots itself
  communicator         = "ssh"
  ssh_username         = "packer"
  ssh_private_key_file = "packer_key"
  ssh_password         = "packer"
  ssh_timeout          = "10m"
  shutdown_timeout     = "5m"

  # Remove the build user, then power off (same pattern as Debian/redos-8-cloud)
  shutdown_command = <<-EOT
    sudo sh -c '
      rm -f /etc/sudoers.d/90-cloud-init-users /etc/sudoers.d/*packer*
      rm -f /etc/ssh/sshd_config.d/*cloud-init*.conf
      userdel -rf packer
      rm -rf /home/packer
      rm -f /root/.bash_history
      # Reset machine identity and cloud-init state as the very last step
      cloud-init clean --logs --seed --configs network
      truncate -s 0 /etc/machine-id
      rm -f /var/lib/dbus/machine-id
      rm -f /etc/ssh/ssh_host_*
      echo localhost > /etc/hostname
      sed -i s/packer-build/localhost/g /etc/hosts
      journalctl --rotate --vacuum-time=1s
      find /var/log -type f -exec truncate -s 0 {} +
      fstrim -av || true
      sync
      shutdown -P now
    '
  EOT

  output_directory = "output"
  vm_name          = "redos-8-wired.qcow2"

  # Compression (same as redos-8-cloud). Without discard=unmap the fstrim in
  # shutdown_command is a no-op, and without disk_compression the output is
  # written uncompressed.
  disk_compression   = true
  disk_discard       = "unmap"
  disk_detect_zeroes = "unmap"
  skip_compaction    = false
}

build {
  sources = ["source.qemu.redos"]

  # Wait for first-boot cloud-init to finish before touching the system
  provisioner "shell" {
    inline = ["sudo cloud-init status --wait"]
  }

  # Packages
  provisioner "shell" {
    inline = [
      "sudo dnf -y makecache",
      "sudo dnf -y upgrade",
      "sudo dnf -y install tmux git vim-enhanced neovim btop curl fastfetch qemu-guest-agent tree eza fzf starship zoxide bash-completion unzip",
      "sudo systemctl enable qemu-guest-agent",
    ]
  }

  # Docker (from the RedOS repo) + Compose v2
  provisioner "shell" {
    inline = [
      "sudo dnf -y install docker-ce docker-ce-cli containerd docker-compose",
      "sudo systemctl enable docker.service containerd.service",
    ]
  }

  # Yazi (not packaged in RedOS)
  provisioner "shell" {
    inline = [
      "curl -fsSL -o /tmp/yazi.zip https://github.com/sxyazi/yazi/releases/download/v26.9.1/yazi-x86_64-unknown-linux-musl.zip",
      "unzip -q /tmp/yazi.zip -d /tmp/yazi",
      "sudo install -m 0755 /tmp/yazi/yazi-x86_64-unknown-linux-musl/yazi /usr/local/bin/yazi",
      "sudo install -m 0755 /tmp/yazi/yazi-x86_64-unknown-linux-musl/ya /usr/local/bin/ya",
      "rm -rf /tmp/yazi.zip /tmp/yazi",
    ]
  }

  # Upload the /etc/ssh/sshd_config.d/00-hardening.conf
  provisioner "file" {
    source      = "files/00-hardening.conf"
    destination = "/tmp/00-hardening.conf"
  }
  provisioner "shell" {
    inline = [
      "sudo install -d -m 0755 /etc/ssh/sshd_config.d",
      "sudo install -o root -g root -m 0644 /tmp/00-hardening.conf /etc/ssh/sshd_config.d/00-hardening.conf",
      "rm -f /tmp/00-hardening.conf",
      # RedOS's stock sshd_config has no Include, unlike Debian's, so keep this guard
      "grep -q '^Include /etc/ssh/sshd_config.d/' /etc/ssh/sshd_config || sudo sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config",
      "sudo sshd -t", # validate
    ]
  }

  # Upload the /etc/issue
  provisioner "file" {
    source      = "../common/issue"
    destination = "/tmp/issue"
  }
  provisioner "shell" {
    inline = [
      "sudo install -o root -g root -m 0644 /tmp/issue /etc/issue",
      "sudo install -o root -g root -m 0644 /tmp/issue /etc/issue.net",
      "rm -f /tmp/issue",
    ]
  }

  # Upload the /etc/motd
  provisioner "file" {
    source      = "../common/motd"
    destination = "/tmp/motd"
  }
  provisioner "shell" {
    inline = [
      "sudo install -o root -g root -m 0644 /tmp/motd /etc/motd",
      "rm -f /tmp/motd",
    ]
  }

  # Bash shell config (cloned from zsh) for new users via /etc/skel
  provisioner "file" {
    source      = "../common/bashrc"
    destination = "/tmp/bashrc"
  }
  provisioner "file" {
    source      = "../common/bash_profile"
    destination = "/tmp/bash_profile"
  }
  provisioner "file" {
    source      = "../common/starship.toml"
    destination = "/tmp/starship.toml"
  }
  provisioner "shell" {
    inline = [
      "sudo install -o root -g root -m 0644 /tmp/bashrc /etc/skel/.bashrc",
      "sudo install -o root -g root -m 0644 /tmp/bash_profile /etc/skel/.bash_profile",
      "sudo install -d -o root -g root -m 0755 /etc/skel/.config",
      "sudo install -o root -g root -m 0644 /tmp/starship.toml /etc/skel/.config/starship.toml",
      "rm -f /tmp/bashrc /tmp/bash_profile /tmp/starship.toml",
    ]
  }

  # Generic cleanup. Identity, host keys, hostname, and cloud-init state are
  # reset in shutdown_command so nothing can recreate them afterwards.
  provisioner "shell" {
    inline = [
      "sudo dnf -y autoremove",
      "sudo dnf clean all",
      "sudo rm -rf /var/cache/dnf",
    ]
  }
}
