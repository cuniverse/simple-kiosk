#!/bin/sh
# Run as root with the path containing this script and the tunnel PUBLIC key.
set -eu
export DEBIAN_FRONTEND=noninteractive
source_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
public_key=${1:?Supply the tunnel public key path}
test "$(id -u)" -eq 0
test -s "$public_key"
ssh-keygen -lf "$public_key" >/dev/null

backup_dir="/var/backups/simple-kiosk-gateway/$(date -u +%Y%m%dT%H%M%SZ)-$$"
install -d -o root -g root -m 0700 "$backup_dir"
cp -a /etc/ssh "$backup_dir/ssh"
if [ -d /etc/nginx ]; then cp -a /etc/nginx "$backup_dir/nginx"; fi

apt-get update
apt-get install -y nginx

if ! id tunnel >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash tunnel
fi
install -d -o tunnel -g tunnel -m 0700 /home/tunnel/.ssh
# Only the public key is copied to the GW; the app keeps its private key.
install -o tunnel -g tunnel -m 0600 "$public_key" /home/tunnel/.ssh/authorized_keys
install -d -o root -g root -m 0755 /usr/local/libexec
install -o root -g root -m 0755 "$source_dir/signage-reset-socket" /usr/local/libexec/signage-reset-socket
install -o root -g root -m 0644 "$source_dir/sshd-signage.conf" /etc/ssh/sshd_config.d/signage.conf

printf '%s\n' 'd /run/signage 0750 tunnel www-data -' >/etc/tmpfiles.d/signage.conf
chmod 0644 /etc/tmpfiles.d/signage.conf
systemd-tmpfiles --create /etc/tmpfiles.d/signage.conf

install -o root -g root -m 0644 "$source_dir/nginx-signage-proxy.conf" /etc/nginx/snippets/signage-proxy.conf
install -o root -g root -m 0644 "$source_dir/nginx-signage.conf" /etc/nginx/sites-available/signage.conf
ln -sfn /etc/nginx/sites-available/signage.conf /etc/nginx/sites-enabled/signage.conf
if [ -L /etc/nginx/sites-enabled/default ]; then
    mv /etc/nginx/sites-enabled/default "$backup_dir/nginx-default-link"
fi

sshd -t
nginx -t
systemctl enable nginx
systemctl reload ssh
systemctl restart nginx
if command -v ufw >/dev/null 2>&1 && ufw status | grep -q '^Status: active'; then
    ufw allow 22/tcp
    ufw allow 80/tcp
fi
printf '%s\n' "Gateway configured. Backup: $backup_dir"
sshd -T -C user=tunnel,host=signage,addr=127.0.0.1 |
    grep -E '^(maxsessions|forcecommand|allowstreamlocalforwarding|streamlocalbindunlink)'
systemctl is-active nginx ssh
