packer {
  required_plugins {
    qemu = {
      source  = "github.com/hashicorp/qemu"
      version = ">= 1.1.0"
    }
  }
}

source "qemu" "system" {
  iso_url      = "file://${path.cwd}/iso/redos-8-20260716.0-Everything-x86_64-DVD1.iso"
  iso_checksum = "file:file://${path.cwd}/iso/redos-8-20260716.0-Everything-x86_64-DVD1.iso.MD5SUM"

  output_directory = "output"
  vm_name          = "redos-8-cloud.qcow2"
  format           = "qcow2"
  accelerator      = "kvm"
  disk_size        = "10G"
  disk_interface   = "virtio-scsi"
  net_device       = "virtio-net"

  cpus   = 2
  memory = 2048

  # Compression
  disk_compression   = true    # qemu-img convert -c on the output
  disk_discard       = "unmap" # lets fstrim actually free blocks
  disk_detect_zeroes = "unmap" # zeroed blocks are dropped too
  skip_compaction    = false   # (default) keep the compaction pass

  headless         = true
  vnc_bind_address = "127.0.0.1"
  vnc_port_min     = 5900
  vnc_port_max     = 5900
  http_directory   = "http"
  boot_wait        = "5s"
  boot_command = [
    "<up>",
    "e<wait2>",
    "<down><down><end>",
    " inst.text inst.ks=http://{{ .HTTPIP }}:{{ .HTTPPort }}/ks.cfg",
    "<f10>"
  ]

  communicator     = "ssh"
  ssh_username     = "packer"
  ssh_password     = "packer-temp-pass"
  ssh_timeout      = "40m"
  shutdown_command = <<-EOT
    sudo sh -c '
      rm -f /etc/sudoers.d/90-packer /etc/sudoers.d/*packer*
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
}

build {
  sources = ["source.qemu.system"]

  # Packages, services, config
  provisioner "shell" {
    inline = [
      "sudo dnf -y remove '*-firmware' fwupd",
      "sudo dnf -y makecache",
      "sudo dnf -y --setopt=install_weak_deps=False upgrade",
      "sudo dnf install -y --setopt=install_weak_deps=False cloud-init cloud-utils-growpart qemu-guest-agent",
      "sudo systemctl enable qemu-guest-agent cloud-init-local cloud-init cloud-config cloud-final",
      "echo 'datasource_list: [ NoCloud, ConfigDrive ]' | sudo tee /etc/cloud/cloud.cfg.d/99-pve.cfg",
    ]
  }

  # Upload the /etc/ssh/sshd_config.d/00-hardening.conf
  provisioner "file" {
    source      = "${path.root}/files/00-hardening.conf"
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

  # Cleanup. Identity, host keys, hostname, and cloud-init state are reset in
  # shutdown_command so nothing can recreate them afterwards.
  provisioner "shell" {
    inline = [
      "sudo passwd -l root",
      "sudo dnf clean all"
    ]
  }
}
