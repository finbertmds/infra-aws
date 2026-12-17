#!/bin/bash
set -euo pipefail

# Arm the timer before any downloads, including on the initial boot.
cat >/etc/systemd/system/lab-stop.timer <<'EOF'
[Unit]
Description=Power off the lab four hours after boot

[Timer]
OnBootSec=4h
AccuracySec=1s
Unit=poweroff.target

[Install]
WantedBy=timers.target
EOF
systemctl daemon-reload
systemctl enable --now lab-stop.timer

export DEBIAN_FRONTEND=noninteractive
apt-get -o Acquire::Retries=3 update
apt-get -o Acquire::Retries=3 install -y docker.io curl git ca-certificates
systemctl enable --now docker
usermod -aG docker ubuntu

work=$(mktemp -d)
cd "$work"
download() {
  curl -fsSL --retry 4 "$1" -o "$2"
}
install_tool() {
  download "$1" "$2"
  download "$1.sha256" "$2.sha256"
  echo "$(awk '{print $1}' "$2.sha256")  $2" | sha256sum -c -
  install -m 0755 "$2" "/usr/local/bin/$2"
}
install_tool https://storage.googleapis.com/minikube/releases/latest/minikube-linux-amd64 minikube
download https://dl.k8s.io/release/stable.txt stable.txt
install_tool "https://dl.k8s.io/release/$(cat stable.txt)/bin/linux/amd64/kubectl" kubectl
download https://get.helm.sh/helm-latest-version helm-version
archive="helm-$(cat helm-version)-linux-amd64.tar.gz"
download "https://get.helm.sh/$archive" "$archive"
download "https://get.helm.sh/$archive.sha256sum" helm.sha256
sha256sum -c helm.sha256
tar xzf "$archive" linux-amd64/helm
install -m 0755 linux-amd64/helm /usr/local/bin/helm
