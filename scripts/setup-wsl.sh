#!/usr/bin/env bash
# Persiapan WSL (Ubuntu) untuk merekam demo NusaKas: asciinema + kubectl.
set -euo pipefail
echo "==> Memasang asciinema, git, curl, dan alat konversi video (butuh password Linux untuk sudo)"
sudo apt-get update -y
sudo apt-get install -y asciinema git curl ffmpeg python3-pyte python3-pil fonts-dejavu-core
if ! command -v kubectl >/dev/null 2>&1; then
  echo "==> Memasang kubectl"
  ver=$(curl -Ls https://dl.k8s.io/release/stable.txt)
  curl -Lo /tmp/kubectl "https://dl.k8s.io/release/${ver}/bin/linux/amd64/kubectl"
  sudo install -m 0755 /tmp/kubectl /usr/local/bin/kubectl
  rm -f /tmp/kubectl
fi
git config --global --add safe.directory "$(cd "$(dirname "$0")/.." && pwd)" || true
echo
asciinema --version
kubectl version --client
ffmpeg -version | head -1
python3 -c "import pyte, PIL; print('pyte + pillow siap (untuk cast2mp4.py)')"
echo
echo "Siap. Take pertama:"
echo '  asciinema rec -i 2 --overwrite casts/01-connect.cast -c "bash scripts/demo.sh connect"'
