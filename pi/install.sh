#!/bin/sh
# Installs the Pi client for the current user: the packages, the script on
# PATH as `facsimile-pi`, and a user service that starts at boot.
#
# Run it from a checkout (`./install.sh`), or piped from the site:
#   curl -fsSL https://facsimile.fyi/pi/install.sh | sh
# Piped, it downloads the script and the service from the same place; the
# site serves what is deployed from main. FACSIMILE_PI_URL picks another
# place, such as a branch on raw.githubusercontent.com.
set -eu

base=${FACSIMILE_PI_URL:-https://facsimile.fyi/pi}
here=$(cd "$(dirname "$0")" && pwd)
if [ ! -f "$here/facsimile_pi.py" ] || [ ! -f "$here/facsimile-pi.service" ]; then
    here=$(mktemp -d)
    trap 'rm -rf "$here"' EXIT
    for f in facsimile_pi.py facsimile-pi.service; do
        curl -fsSL "$base/$f" -o "$here/$f"
    done
fi

sudo apt-get install -y chromium python3-pil python3-websocket

mkdir -p "$HOME/.local/lib/facsimile-pi" "$HOME/.local/bin" "$HOME/.config/systemd/user"
install -m 755 "$here/facsimile_pi.py" "$HOME/.local/lib/facsimile-pi/facsimile_pi.py"
ln -sf "$HOME/.local/lib/facsimile-pi/facsimile_pi.py" "$HOME/.local/bin/facsimile-pi"
install -m 644 "$here/facsimile-pi.service" "$HOME/.config/systemd/user/facsimile-pi.service"

# A user service runs without anyone logged in only with lingering on.
sudo loginctl enable-linger "$USER"
systemctl --user daemon-reload

echo "Installed. Next:"
case ":$PATH:" in
*":$HOME/.local/bin:"*) ;;
*) echo "  (log out and back in, or run: export PATH=\"\$HOME/.local/bin:\$PATH\")" ;;
esac
echo "  facsimile-pi claim you@example.com"
echo "  facsimile-pi scan"
echo "  facsimile-pi printer network <address>"
echo "  systemctl --user enable --now facsimile-pi"
