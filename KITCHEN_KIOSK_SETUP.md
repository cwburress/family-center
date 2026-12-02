# Raspberry Pi Kitchen Kiosk & Family Center Setup Guide

Complete guide to setting up a Raspberry Pi (Debian 13 / Raspberry Pi OS Lite 64-bit) behind an HDMI monitor to host **Family Center** and display it full-screen with automatic nightly monitor backlight sleep/wake.

---

## 1. Base OS & Packages

Flash **Raspberry Pi OS Lite (64-bit)** (or Debian 13 `trixie`) with SSH enabled and a non-root user (referred to below as `<USER>`).

Update the system and install Python, the Wayland kiosk compositor (`sway`), Chromium, HDMI power tools (`wlr-randr`, `ddcutil`), and color emoji support (required so weather icons like `☀️` render in full color instead of monochrome):

```bash
sudo apt update && sudo apt upgrade -y
sudo apt install -y git python3-venv python3-pip curl \
  sway chromium wlr-randr ddcutil fonts-noto-color-emoji
```

---

## 2. Wi-Fi & Static IP Setup (`nmcli`)

If the Pi will run on Wi-Fi behind the monitor instead of Ethernet:

1. **Set the Wi-Fi regulatory domain** (prevents missing 5 GHz channels):
   ```bash
   sudo iw reg set US
   sudo nmcli radio wifi on
   sudo nmcli dev wifi rescan
   nmcli dev wifi list
   ```

2. **Create the Wi-Fi profile with a static IP** (specifying `wifi-sec.key-mgmt wpa-psk` avoids `property is missing` errors on mixed WPA2/WPA3 routers):
   ```bash
   sudo nmcli con add type wifi ifname wlan0 con-name '<WIFI_SSID>' ssid '<WIFI_SSID>' \
     wifi-sec.key-mgmt wpa-psk \
     wifi-sec.psk '<WIFI_PASSWORD>' \
     ipv4.method manual \
     ipv4.addresses <STATIC_IP>/24 \
     ipv4.gateway <ROUTER_IP> \
     ipv4.dns '<ROUTER_IP>' \
     connection.autoconnect yes

   sudo nmcli con up '<WIFI_SSID>'
   ```

3. **Prevent Ethernet/Wi-Fi IP conflicts:** If `eth0` previously held `<STATIC_IP>`, set `eth0` to DHCP (or disable autoconnect):
   ```bash
   sudo nmcli con mod 'netplan-eth0' ipv4.method auto ipv4.addresses '' ipv4.gateway '' ipv4.dns '' connection.autoconnect no
   ```

---

## 3. Deploy Family Center

1. **Clone the repository and create a Python virtual environment:**
   ```bash
   git clone https://github.com/cwburress/family-center.git ~/family_center
   cd ~/family_center
   python3 -m venv venv
   ./venv/bin/pip install flask gunicorn python-dotenv requests \
     google-api-python-client google-auth-httplib2 google-auth-oauthlib
   ```

2. **Configure environment & Google Calendar credentials:**
   ```bash
   cp .env.example .env
   nano .env
   ```
   - Place your Google OAuth `credentials.json` in `~/family_center/`.
   - Run `./venv/bin/python get_token.py` (or `auth_calendar.bat` on Windows and copy `token.json` over) to authorize Google Calendar and generate `token.json`.
   - Copy `menu.sample.json` → `is_menu.json` (and optionally `ps_menu.json`, `ms_menu.json`, `hs_menu.json`) and `activity.sample.json` → `activity.json` if starting fresh (or set `MENU_SYNC_URL=https://www.swadofel.com/is_menu.json` in `.env` to auto-sync available school menus daily with no manual uploads).

3. **Create the `systemd` service** (`/etc/systemd/system/familycenter.service`):
   ```ini
   [Unit]
   Description=Gunicorn instance to serve Family Center
   After=network-online.target
   Wants=network-online.target

   [Service]
   User=<USER>
   Group=www-data
   WorkingDirectory=/home/<USER>/family_center
   Environment="PATH=/home/<USER>/family_center/venv/bin"
   ExecStart=/home/<USER>/family_center/venv/bin/gunicorn --workers 2 --bind 0.0.0.0:8000 app:app
   Restart=always
   RestartSec=5

   [Install]
   WantedBy=multi-user.target
   ```

4. **Enable and start the service:**
   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable --now familycenter.service
   curl -I http://127.0.0.1:8000/
   ```

---

## 4. Full-Screen Wayland Kiosk (`sway` + `chromium`)

1. **Create `~/.config/sway/config`** (auto-hides the mouse cursor after 1 second and launches Chromium full-screen):
   ```bash
   mkdir -p ~/.config/sway
   cat > ~/.config/sway/config << 'EOF'
   default_border none
   seat * hide_cursor 1000
   seat * hide_cursor when-typing enable
   output HDMI-A-1 enable
   exec chromium --kiosk --noerrdialogs --disable-infobars --no-first-run --disable-session-crashed-bubble --check-for-update-interval=31536000 http://127.0.0.1:8000/
   EOF
   ```

2. **Create `~/kiosk.sh`** (waits for Gunicorn on port `8000`, then starts `sway`):
   ```bash
   cat > ~/kiosk.sh << 'EOF'
   #!/usr/bin/env bash
   for _ in $(seq 1 30); do
     if curl -sf http://127.0.0.1:8000/ >/dev/null 2>&1; then
       break
     fi
     sleep 1
   done
   export XDG_RUNTIME_DIR="/run/user/$(id -u)"
   exec sway
   EOF
   chmod +x ~/kiosk.sh
   ```

2. **Auto-launch `kiosk.sh` on `tty1` login** (append to `~/.bash_profile`):
   ```bash
   cat >> ~/.bash_profile << 'EOF'

   if [ -z "$WAYLAND_DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ]; then
     exec ~/kiosk.sh
   fi
   EOF
   ```

3. **Enable `tty1` console autologin** so the Pi boots straight into the calendar after any reboot or power outage:
   ```bash
   sudo mkdir -p /etc/systemd/system/getty@tty1.service.d
   printf '[Service]\nExecStart=\nExecStart=-/sbin/agetty --autologin %s --noclear %%I $TERM\n' "$USER" \
     | sudo tee /etc/systemd/system/getty@tty1.service.d/autologin.conf
   sudo systemctl daemon-reload
   sudo systemctl restart getty@tty1
   ```

---

## 5. Automatic Monitor Backlight Off/On Schedule (`wlr-randr`)

1. **Verify your connected HDMI output name** (usually `HDMI-A-1`):
   ```bash
   head -n 1 /sys/class/drm/card*-HDMI*/status
   ```

2. **Create `~/screen-off.sh` and `~/screen-on.sh`:**
   ```bash
   cat > ~/screen-off.sh << 'EOF'
   #!/usr/bin/env bash
   export XDG_RUNTIME_DIR="/run/user/$(id -u)"
   export SWAYSOCK="$(ls -t "$XDG_RUNTIME_DIR"/sway-ipc.*.sock 2>/dev/null | head -n 1)"
   if [ -n "$SWAYSOCK" ]; then
     exec swaymsg output HDMI-A-1 dpms off
   fi
   export WAYLAND_DISPLAY="$(ls -t "$XDG_RUNTIME_DIR"/wayland-* 2>/dev/null | grep -v '\.lock$' | head -n 1 | xargs -r basename)"
   exec wlr-randr --output HDMI-A-1 --off
   EOF
   chmod +x ~/screen-off.sh

   cat > ~/screen-on.sh << 'EOF'
   #!/usr/bin/env bash
   export XDG_RUNTIME_DIR="/run/user/$(id -u)"
   export SWAYSOCK="$(ls -t "$XDG_RUNTIME_DIR"/sway-ipc.*.sock 2>/dev/null | head -n 1)"
   if [ -n "$SWAYSOCK" ]; then
     exec swaymsg output HDMI-A-1 dpms on
   fi
   export WAYLAND_DISPLAY="$(ls -t "$XDG_RUNTIME_DIR"/wayland-* 2>/dev/null | grep -v '\.lock$' | head -n 1 | xargs -r basename)"
   exec wlr-randr --output HDMI-A-1 --on
   EOF
   chmod +x ~/screen-on.sh
   ```

3. **Create daily `systemd --user` timers** (default: **10:00 PM off / 6:00 AM on**):
   ```bash
   mkdir -p ~/.config/systemd/user

   cat > ~/.config/systemd/user/kiosk-screen-off.service << EOF
   [Unit]
   Description=Turn off kitchen monitor HDMI output
   [Service]
   Type=oneshot
   ExecStart=/home/$USER/screen-off.sh
   EOF

   cat > ~/.config/systemd/user/kiosk-screen-off.timer << 'EOF'
   [Unit]
   Description=Turn off kitchen monitor at 10:00 PM
   [Timer]
   OnCalendar=*-*-* 22:00:00
   Persistent=false
   [Install]
   WantedBy=timers.target
   EOF

   cat > ~/.config/systemd/user/kiosk-screen-on.service << EOF
   [Unit]
   Description=Turn on kitchen monitor HDMI output
   [Service]
   Type=oneshot
   ExecStart=/home/$USER/screen-on.sh
   EOF

   cat > ~/.config/systemd/user/kiosk-screen-on.timer << 'EOF'
   [Unit]
   Description=Turn on kitchen monitor at 6:00 AM
   [Timer]
   OnCalendar=*-*-* 06:00:00
   Persistent=false
   [Install]
   WantedBy=timers.target
   EOF

   sudo loginctl enable-linger "$USER"
   systemctl --user daemon-reload
   systemctl --user enable --now kiosk-screen-off.timer kiosk-screen-on.timer
   systemctl --user list-timers 'kiosk-screen-*'
   ```

4. **Test the monitor sleep/wake immediately:**
   ```bash
   systemctl --user start kiosk-screen-off.service && sleep 5 && systemctl --user start kiosk-screen-on.service
   ```

---

## 6. Automatic Nightly GitHub Updates (`auto_update.sh`)

To have a kiosk automatically pull new releases from `main` overnight (without touching `.env`, `token.json`, `bg_settings.json`, `layout_config.json`, or `*_menu.json`):

1. **Make `auto_update.sh` executable:**
   ```bash
   chmod +x ~/family_center/auto_update.sh
   ```

2. **Create a 3:00 AM `systemd` service & timer:**
   ```bash
   sudo tee /etc/systemd/system/familycenter-update.service > /dev/null << EOF
   [Unit]
   Description=Auto-update Family Center from GitHub main
   After=network-online.target
   Wants=network-online.target

   [Service]
   Type=oneshot
   User=$USER
   WorkingDirectory=/home/$USER/family_center
   ExecStart=/home/$USER/family_center/auto_update.sh
   EOF

   sudo tee /etc/systemd/system/familycenter-update.timer > /dev/null << 'EOF'
   [Unit]
   Description=Check GitHub for Family Center updates daily at 3:00 AM

   [Timer]
   OnCalendar=*-*-* 03:00:00
   Persistent=true

   [Install]
   WantedBy=timers.target
   EOF

   sudo systemctl daemon-reload
   sudo systemctl enable --now familycenter-update.timer
   ```

   *(Note: Allow passwordless `systemctl restart familycenter` in `/etc/sudoers.d/` if your install uses `systemd` instead of `restart.sh`.)*


