#!/bin/sh
# Installs the Pi client for the current user: the packages, the script on
# PATH as `facsimile-pi`, and a user service that starts at boot.
set -eu
here=$(cd "$(dirname "$0")" && pwd)

sudo apt-get install -y chromium python3-pil python3-websocket

mkdir -p "$HOME/.local/lib/facsimile-pi" "$HOME/.local/bin" "$HOME/.config/systemd/user"
install -m 755 "$here/facsimile_pi.py" "$HOME/.local/lib/facsimile-pi/facsimile_pi.py"
ln -sf "$HOME/.local/lib/facsimile-pi/facsimile_pi.py" "$HOME/.local/bin/facsimile-pi"
install -m 644 "$here/facsimile-pi.service" "$HOME/.config/systemd/user/facsimile-pi.service"

# A user service runs without anyone logged in only with lingering on.
sudo loginctl enable-linger "$USER"
systemctl --user daemon-reload

echo "Installed. Next:"
echo "  facsimile-pi claim you@example.com"
echo "  facsimile-pi scan"
echo "  facsimile-pi printer network <address>"
echo "  systemctl --user enable --now facsimile-pi"
