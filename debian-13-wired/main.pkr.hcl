packer {
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = ">= 1.1.0"
    }
  }
}

variable "base_url" {
  type    = string
  default = "https://cloud.debian.org/images/cloud/trixie/latest"
}

source "qemu" "system" {
  # Base image: boot the cloud image directly, no ISO install
  iso_url          = "${var.base_url}/debian-13-generic-amd64.qcow2"
  iso_checksum     = "file:${var.base_url}/SHA512SUMS"
  disk_image       = true
  use_backing_file = false # true = small overlay depending on the base file
  disk_size        = "10G" # grown at first boot by cloud-init growpart
  format           = "qcow2"

  output_directory = "output"
  vm_name          = "debian-13-wired.qcow2"

  # VM hardware (genericcloud kernel needs virtio)
  accelerator    = "kvm"
  cpus           = 2
  memory         = 2048
  disk_interface = "virtio"
  net_device     = "virtio-net"
  headless       = true # set false to watch the console

  # Compression
  disk_compression   = true    # qemu-img convert -c on the output
  disk_discard       = "unmap" # lets fstrim actually free blocks
  disk_detect_zeroes = "unmap" # zeroed blocks are dropped too
  skip_compaction    = false   # (default) keep the compaction pass

  # cloud-init seed, attached as a CD labelled "cidata"
  # (needs xorriso, genisoimage or mkisofs on the host)
  cd_label = "cidata"
  cd_files = [
    "cloud-init/user-data",
    "cloud-init/meta-data",
  ]

  # No boot_command needed: the image boots itself
  communicator     = "ssh"
  ssh_username     = "packer"
  ssh_password     = "packer"
  ssh_timeout      = "5m"
  shutdown_timeout = "5m"
  shutdown_command = <<-EOT
    sudo sh -c '
      rm -f /etc/sudoers.d/90-cloud-init-users /etc/sudoers.d/*packer*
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
      sync
      shutdown -P now
    '
  EOT
}

build {
  sources = ["source.qemu.system"]

  # Wait for first-boot cloud-init to finish before touching the system
  provisioner "shell" {
    inline = ["sudo cloud-init status --wait"]
  }

  # Packages
  provisioner "shell" {
    inline = [
      "sudo apt-get update",
      "sudo DEBIAN_FRONTEND=noninteractive apt-get -y upgrade",
      "sudo DEBIAN_FRONTEND=noninteractive apt-get -y install tmux git vim neovim btop curl fastfetch qemu-guest-agent tree eza fzf starship zoxide bash-completion unzip",
    ]
  }

  # Yazi (not packaged in Debian)
  provisioner "shell" {
    inline = [
      "curl -fsSL -o /tmp/yazi.zip https://github.com/sxyazi/yazi/releases/download/v26.9.1/yazi-x86_64-unknown-linux-musl.zip",
      "unzip -q /tmp/yazi.zip -d /tmp/yazi",
      "sudo install -m 0755 /tmp/yazi/yazi-x86_64-unknown-linux-musl/yazi /usr/local/bin/yazi",
      "sudo install -m 0755 /tmp/yazi/yazi-x86_64-unknown-linux-musl/ya /usr/local/bin/ya",
      "rm -rf /tmp/yazi.zip /tmp/yazi",
    ]
  }

  # Docker (official repo) + Compose v2 plugin
  provisioner "shell" {
    inline = [
      "sudo install -m 0755 -d /etc/apt/keyrings",
      "sudo curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc",
      "sudo chmod a+r /etc/apt/keyrings/docker.asc",
      "echo \"deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian trixie stable\" | sudo tee /etc/apt/sources.list.d/docker.list > /dev/null",
      "sudo apt-get update",
      "sudo DEBIAN_FRONTEND=noninteractive apt-get -y install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin",
      "sudo systemctl enable docker.service containerd.service",
    ]
  }

  # Make networkd's DHCPv4 client identifier MAC-based (systemd >= 257).
  provisioner "file" {
    source      = "${path.root}/files/99-dhcp-client-id.conf"
    destination = "/tmp/99-dhcp-client-id.conf"
  }
  provisioner "shell" {
    inline = [
      "sudo install -d -o root -g root -m 0755 /etc/systemd/networkd.conf.d",
      "sudo install -o root -g root -m 0644 /tmp/99-dhcp-client-id.conf /etc/systemd/networkd.conf.d/99-dhcp-client-id.conf",
      "rm -f /tmp/99-dhcp-client-id.conf",
    ]
  }

  # Upload the /etc/ssh/sshd_config.d/00-hardening.conf
  provisioner "file" {
    source      = "${path.root}/files/00-hardening.conf"
    destination = "/tmp/00-hardening.conf"
  }
  provisioner "shell" {
    inline = [
      "sudo install -o root -g root -m 0644 /tmp/00-hardening.conf /etc/ssh/sshd_config.d/00-hardening.conf",
      "rm -f /tmp/00-hardening.conf",
      "sudo sshd -t", # validate
    ]
  }

  # Upload the /etc/issue
  provisioner "file" {
    source      = "${path.root}/../common/issue"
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
    source      = "${path.root}/../common/motd"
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
    source      = "${path.root}/../common/bashrc"
    destination = "/tmp/bashrc"
  }
  provisioner "file" {
    source      = "${path.root}/../common/bash_profile"
    destination = "/tmp/bash_profile"
  }
  provisioner "file" {
    source      = "${path.root}/../common/starship.toml"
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
      "sudo apt-get -y autoremove --purge",
      "sudo apt-get clean",
    ]
  }
}
