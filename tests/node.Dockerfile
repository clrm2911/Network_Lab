# Stand-in for a Vagrant VM: systemd, sshd and a "vagrant" user.
FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y systemd systemd-sysv dbus python3 sudo \
      openssh-server openssh-client iproute2 kmod iptables netplan.io busybox curl \
 && useradd -m -s /bin/bash vagrant \
 && rm -f /usr/sbin/policy-rc.d \
 && systemctl mask systemd-udevd.service systemd-udevd-kernel.socket systemd-udevd-control.socket \
      systemd-modules-load.service getty.target
CMD ["/sbin/init"]
