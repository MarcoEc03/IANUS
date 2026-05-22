#!/bin/bash

# ==============================================================================
# SCRIPT NAME: vulcano
# DESCRIPTION: Automates the setup of the evolved IANUS Kiosk System architecture.
#              Installs dependencies and provisions the following modules:
#              - IANUS: Main orchestrator script triggered on GUI startup.
#              - EOLO: Network automation (LAN/Wi-Fi IANUS via DHCP, intranet only),
#                      Web Server management, and 15s pause/reboot staging loop.
#              - MERCURIUM: Automated USB synchronization engine for "IANUS" keys.
#              - VLC: Hardened, borderless video output tracking /IANUS/src/.
#              - WEB UI: Dashboard with Uptime monitor, upload engine and power controls.
# ==============================================================================

# Ensure the script is run with root/sudo privileges
if [ "$EUID" -ne 0 ]; then
  echo "[-] Please run as root (sudo ./vulcano)"
  exit 1
fi

# Detect the non-root username who triggered sudo
TARGET_USER=${SUDO_USER:-user}
USER_HOME=$(eval echo "~$TARGET_USER")

# Absolute system paths based on the evolution requirements
IANUS_ROOT="/IANUS"
IANUS_SRC="$IANUS_ROOT/src"
IANUS_BIN="$IANUS_ROOT/bin"
IANUS_WEB_TMP="$IANUS_ROOT/WEB-TMP"

echo "[+] Starting VULCANO installer for evolved IANUS environment..."

# ------------------------------------------------------------------------------
# PART 1: System Provisioning & Directory Setup
# ------------------------------------------------------------------------------
echo "[+] Part 1: Installing essential packages and creating folder structure..."
apt update
apt install -y xorg openbox vlc unclutter-xfixes network-manager rsync nginx php-fpm blkid ffmpeg sudo dbus-x11

# Enforce system-wide standardized directory layout
mkdir -p "$IANUS_SRC"
mkdir -p "$IANUS_BIN"
mkdir -p "$IANUS_WEB_TMP"

# ------------------------------------------------------------------------------
# PART 2: Auto-Login Configuration (tty1)
# ------------------------------------------------------------------------------
echo "[+] Part 2: Adjusting TTY1 properties for headless automatic user login..."
GETTY_DIR="/etc/systemd/system/getty@tty1.service.d"
mkdir -p "$GETTY_DIR"

cat << EOF > "$GETTY_DIR/override.conf"
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin $TARGET_USER --noclear %I \$TERM
EOF

systemctl daemon-reload

# ------------------------------------------------------------------------------
# PART 3: Graphic Stack Integration (Xorg & Openbox Initialization)
# ------------------------------------------------------------------------------
echo "[+] Part 3: Hooking Xorg to TTY1 and configuring minimal window manager..."

# Force automatic startx on shell entry
BASH_PROF="$USER_HOME/.bash_profile"
if ! grep -q "startx" "$BASH_PROF" 2>/dev/null; then
cat << 'EOF' >> "$BASH_PROF"
if [ -z "$DISPLAY" ] && [ "$XDG_VTNR" -eq 1 ]; then
  exec startx -- -nocursor
fi
EOF
fi

# Point Openbox autostart file directly to our main orchestrator: IANUS
OPENBOX_AUTOSTART_DIR="$USER_HOME/.config/openbox"
mkdir -p "$OPENBOX_AUTOSTART_DIR"

cat << EOF > "$OPENBOX_AUTOSTART_DIR/autostart"
unclutter-xfixes --timeout 0 &
bash $IANUS_BIN/IANUS
EOF

chown -R "$TARGET_USER:$TARGET_USER" "$USER_HOME/.config" "$BASH_PROF"

# ------------------------------------------------------------------------------
# PART 4: Disabling Physical Keyboard and Mouse Inputs
# ------------------------------------------------------------------------------
echo "[+] Part 4: Locking interactive hardware interfaces..."
UDEV_INPUT_RULES="/etc/udev/rules.d/99-disable-input.rules"

cat << 'EOF' > "$UDEV_INPUT_RULES"
SUBSYSTEM=="input", ENV{ID_INPUT_KEYBOARD}=="1", RUN+="/bin/sh -c 'echo disable > /sys$env{DEVPATH}/../inhibited'"
SUBSYSTEM=="input", ENV{ID_INPUT_MOUSE}=="1", RUN+="/bin/sh -c 'echo disable > /sys$env{DEVPATH}/../inhibited'"
EOF

# ------------------------------------------------------------------------------
# PART 5: Module Deployment - EOLO (Intranet Networking & Web Loop)
# ------------------------------------------------------------------------------
echo "[+] Part 5: Deploying EOLO sub-module with Global Internet Block..."

# Write a global configuration rule for NetworkManager.
# This forces ALL current and future interfaces (Ethernet/Wi-Fi) to drop the Default Gateway.
mkdir -p /etc/NetworkManager/conf.d
cat << 'EOF' > /etc/NetworkManager/conf.d/99-intranet-only.conf
[connection]
ipv4.never-default=true
ipv6.never-default=true
EOF

cat << EOF > "$IANUS_BIN/EOLO"
#!/bin/bash
# ==============================================================================
# SUB-MODULE: EOLO
# RESPONSIBILITY: Manages network profiles, triggers web server stacks, and
#                 monitors WEB-TMP. On valid upload, pauses VLC, counts down 
#                 15 seconds, moves the file to SRC, and reboots.
# ==============================================================================
echo "[EOLO] Running local-only network and web service checks..."

systemctl restart NetworkManager

WIFI_CONN="/etc/NetworkManager/system-connections/IANUS.nmconnection"

if [ ! -f "\$WIFI_CONN" ]; then
    cat << 'INNER_EOF' > "\$WIFI_CONN"
[connection]
id=IANUS
uuid=b2c3d4e5-f6a7-8b9c-0d1e-2f3a4b5c6d7e
type=wifi
autoconnect=true

[wifi]
mode=infrastructure
ssid=IANUS

[wifi-security]
auth-alg=open
key-mgmt=wpa-psk
psk=IANUS

[ipv4]
method=auto

[ipv6]
method=auto
INNER_EOF
    chmod 600 "\$WIFI_CONN"
    systemctl restart NetworkManager
fi

systemctl start nginx
systemctl start php*-fpm

(
while true; do
    if [ \$(ls -A "$IANUS_WEB_TMP") ]; then
        for FILE in "$IANUS_WEB_TMP"/*; do
            if [ -f "\$FILE" ]; then
                FILENAME=\$(basename "\$FILE")
                echo "[EOLO] Verifying integrity for uploaded file: \$FILENAME"
                
                ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1 "\$FILE" > /dev/null 2>&1
                
                if [ \$? -eq 0 ]; then
                    echo "[EOLO] File intact. Halting VLC playback stream..."
                    
                    export DISPLAY=:0
                    dbus-send --type=method_call --dest=org.mpris.MediaPlayer2.vlc /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player.Pause > /dev/null 2>&1
                    if [ \$? -ne 0 ]; then
                        pkill -STOP vlc > /dev/null 2>&1
                    fi
                    
                    for i in {15..1}; do
                        echo "[EOLO] Web media update validated. Rebooting machine in \$i seconds..."
                        sleep 1
                    done
                    
                    echo "[EOLO] Performing file deployment swap..."
                    rm -rf "$IANUS_SRC"/*
                    mv "\$FILE" "$IANUS_SRC/\$FILENAME"
                    
                    echo "[EOLO] Initializing system reboot..."
                    sudo /sbin/reboot
                    exit 0
                else
                    echo "[EOLO] File corrupted or truncated: \$FILENAME. Purging file."
                    rm -f "\$FILE"
                fi
            fi
        done
    fi
    sleep 2
done
) &
EOF

# ------------------------------------------------------------------------------
# PART 6: Module Deployment - MERCURIUM (USB Storage Component)
# ------------------------------------------------------------------------------
echo "[+] Part 6: Deploying MERCURIUM sub-module..."

cat << EOF > "$IANUS_BIN/MERCURIUM"
#!/bin/bash
# ==============================================================================
# SUB-MODULE: MERCURIUM
# RESPONSIBILITY: Scans for USB keys labeled 'IANUS'. Validates a file in root
#                 named exactly 'video' (with mp4, m4a, mov extensions), under 4GB,
#                 pauses VLC, counts down 15s, wipes old content, moves file to SRC.
# ==============================================================================
TARGET_DIR="$IANUS_SRC"
MOUNT_POINT="/mnt/IANUS_USB"

# Find block device labeled 'IANUS'
DEV=\$(blkid -L "IANUS")

if [ -n "\$DEV" ]; then
    echo "[MERCURIUM] 'IANUS' target storage unit detected. Initializing check..."
    mkdir -p "\$MOUNT_POINT"
    mount "\$DEV" "\$MOUNT_POINT"
    
    # Locate a file named 'video' with any casing and valid extensions in the root directory
    USB_FILE=\$(find "\$MOUNT_POINT" -maxdepth 1 -type f -iname "video.*" | head -n 1)
    
    if [ -n "\$USB_FILE" ]; then
        EXT=\$(echo "\${USB_FILE##*.}" | tr '[:upper:]' '[:lower:]')
        
        if [[ "\$EXT" == "mp4" || "\$EXT" == "m4a" || "\$EXT" == "mov" ]]; then
            FILE_SIZE=\$(stat -c%s "\$USB_FILE")
            MAX_SIZE=4294967296
            
            if [ \$FILE_SIZE -lt \$MAX_SIZE ]; then
                ffprobe -v error -show_entries format=duration -of default=noprint_wrappers=1 "\$USB_FILE" > /dev/null 2>&1
                
                if [ \$? -eq 0 ]; then
                    echo "[MERCURIUM] File validated. Halting VLC playback stream..."
                    
                    # Try to pause VLC gracefully via DBus (MPRIS)
                    export DISPLAY=:0
                    dbus-send --type=method_call --dest=org.mpris.MediaPlayer2.vlc /org/mpris/MediaPlayer2 org.mpris.MediaPlayer2.Player.Pause > /dev/null 2>&1
                    if [ \$? -ne 0 ]; then
                        pkill -STOP vlc > /dev/null 2>&1
                    fi
                    
                    # 15-second countdown loop
                    for i in {15..1}; do
                        echo "[MERCURIUM] Critical USB media update ingested. Rebooting machine in \$i seconds..."
                        sleep 1
                    done
                    
                    echo "[MERCURIUM] Swapping library contents..."
                    # Wipe previous contents inside destination source folder
                    rm -rf "\$TARGET_DIR"/*
                    
                    # Move target file into kiosk database tracking folder
                    NEW_NAME="video.\$EXT"
                    cp "\$USB_FILE" "\$TARGET_DIR/\$NEW_NAME"
                    
                    umount "\$MOUNT_POINT"
                    echo "[MERCURIUM] Initializing scheduled machine warm reset..."
                    sudo /sbin/reboot
                    exit 0
                else
                    echo "[MERCURIUM] Error: File 'video' inside root is corrupted."
                fi
            else
                echo "[MERCURIUM] Error: Target file size exceeds maximum 4GB boundary."
            fi
        else
            echo "[MERCURIUM] Error: File 'video' found but format extension .\$EXT is not supported."
        fi
    else
        echo "[MERCURIUM] Error: No file named 'video' discovered in USB root partition."
    fi
    
    umount "\$MOUNT_POINT" 2>/dev/null
else
    echo "[MERCURIUM] Automated drive hook scanned, but no active 'IANUS' partition mapped."
fi
EOF

# Link MERCURIUM to hotplug hardware hooks (runs dynamically when a storage partition is inserted)
UDEV_USB_RULES="/etc/udev/rules.d/99-mercurius-usb.rules"
cat << EOF > "$UDEV_USB_RULES"
SUBSYSTEM=="block", ACTION=="add", ENV{ID_FS_LABEL}=="IANUS", RUN+="/bin/bash $IANUS_BIN/MERCURIUM"
EOF

# ------------------------------------------------------------------------------
# PART 7: Master Module Deployment - IANUS (Orchestrator Core)
# ------------------------------------------------------------------------------
echo "[+] Part 7: Deploying primary master orchestrator script: IANUS..."

cat << EOF > "$IANUS_BIN/IANUS"
#!/bin/bash
export DISPLAY=:0

# 1. Fire up network and web monitoring environment via EOLO
bash $IANUS_BIN/EOLO

# 2. Fire up usb syncing module on startup to parse pre-inserted drives
bash $IANUS_BIN/MERCURIUM

# 3. Enter infinite loop executing pristine VLC instance with MPRIS control layer active
echo "[IANUS] Shifting control execution flow directly to VLC engine..."
while true; do
    vlc --fullscreen \\
        --loop \\
        --no-video-title-show \\
        --no-qt-fs-controller \\
        --one-instance \\
        --no-osd \\
        --control dbus \\
        "$IANUS_SRC/"
    
    sleep 2
done
EOF

chmod +x "$IANUS_BIN/IANUS" "$IANUS_BIN/EOLO" "$IANUS_BIN/MERCURIUM"

# ------------------------------------------------------------------------------
# PART 8: Web Dashboard Uplink & Sudo Permissions Config
# ------------------------------------------------------------------------------
echo "[+] Part 8: Provisioning Web Server and custom Sudo execution policies..."

# Grant www-data explicit permission to call reboot/shutdown binaries without a password
SUDOERS_WEB="/etc/sudoers.d/www-data-reboot"
cat << 'EOF' > "$SUDOERS_WEB"
www-data ALL=(ALL) NOPASSWD: /sbin/reboot, /sbin/shutdown
EOF
chmod 0440 "$SUDOERS_WEB"

# Configure specific read/write access permissions on the core video repository
chown -R "$TARGET_USER:www-data" "$IANUS_ROOT"
chmod -R 775 "$IANUS_ROOT"

cat << EOF > /var/www/html/index.php
<?php
\$target_dir = "$IANUS_WEB_TMP/";
\$message = "";

// 1. Calculate Device Uptime via /proc/uptime for ultra-light execution
\$uptime_string = "N/A";
if (is_readable('/proc/uptime')) {
    \$str = file_get_contents('/proc/uptime');
    \$num = floatval(explode(' ', \$str));
    
    \$days = floor(\$num / 86400);
    \$hours = floor((\$num % 86400) / 3600);
    \$mins = floor((\$num % 3600) / 60);
    
    \$uptime_string = "";
    if (\$days > 0) \$uptime_string .= "\$days days, ";
    if (\$hours > 0) \$uptime_string .= "\$hours hours, ";
    \$uptime_string .= "\$mins minutes";
}

// 2. Handle System Power Actions
if (isset(\$_POST['action'])) {
    if (\$_POST['action'] === 'reboot_now') {
        shell_exec('sudo /sbin/reboot');
        exit;
    } 
    elseif (\$_POST['action'] === 'reboot_scheduled' && !empty(\$_POST['reboot_time'])) {
        \$time = escapeshellarg(\$_POST['reboot_time']);
        shell_exec('sudo /sbin/shutdown -c > /dev/null 2>&1');
        shell_exec("sudo /sbin/shutdown -r \$time 'Scheduled IANUS Dashboard maintenance' > /dev/null 2>&1");
        \$message = "<h3 style='color:green;'>[+] System reboot successfully scheduled at: " . htmlspecialchars(\$_POST['reboot_time']) . "</h3>";
    }
}

// 3. Handle File Media Upload Processing
if (isset(\$_FILES["file"])) {
    \$filename = basename(\$_FILES["file"]["name"]);
    \$target_file = \$target_dir . \$filename;
    \$ext = strtolower(pathinfo(\$target_file, PATHINFO_EXTENSION));
    
    \$allowed = array('mp4', 'mov', 'avi', 'wmv', 'mkv', 'gif', 'png', 'jpg');
    
    if (!in_array(\$ext, \$allowed)) {
        \$message = "<h3 style='color:red;'>[-] Error: Invalid file format.</h3>";
    } elseif (\$_FILES["file"]["size"] > 4294967296) { 
        \$message = "<h3 style='color:red;'>[-] Error: File exceeds maximum allowed size of 4GB.</h3>";
    } else {
        if (move_uploaded_file(\$_FILES["file"]["tmp_name"], \$target_file)) {
            \$message = "<h3 style='color:green;'>[+] File uploaded. EOLO is verifying its integrity...</h3>";
        } else {
            \$message = "<h3 style='color:red;'>[-] Error writing file to staging directory.</h3>";
        }
    }
}
?>
<!DOCTYPE html>
<html lang="en">
<head>
    <meta charset="UTF-8">
    <title>IANUS Control Dashboard</title>
    <style>
        body { font-family: sans-serif; margin: 40px; background: #f4f4f9; color: #333; }
        .container { background: #fff; padding: 30px; border-radius: 8px; box-shadow: 0 4px 6px rgba(0,0,0,0.1); max-width: 500px; margin: auto; }
        .section { border-bottom: 1px solid #ddd; padding-bottom: 20px; margin-bottom: 20px; }
        .uptime-box { background: #e6f2ff; padding: 10px 15px; border-radius: 4px; font-weight: bold; margin-bottom: 20px; border-left: 4px solid #0066cc; }
        input[type=file], input[type=time] { margin: 15px 0; display: block; padding: 5px; }
        input[type=submit], button { background: #0066cc; color: #fff; border: 0; padding: 10px 20px; border-radius: 4px; cursor: pointer; }
        .btn-danger { background: #cc3333; }
    </style>
</head>
<body>
<div class="container">
    <h2>IANUS Kiosk Operations Command</h2>
    
    <!-- System Telemetry Status -->
    <div class="uptime-box">
        Device Uptime: <?php echo \$uptime_string; ?>
    </div>

    <div class="section">
        <h3>Media Uplink Management</h3>
        <form action="index.php" method="post" enctype="multipart/form-data">
            <input type="file" name="file" required>
            <input type="submit" value="Upload & Verify File">
        </form>
    </div>
    <div class="section">
        <h3>System Power Controls</h3>
        <form action="index.php" method="post" style="margin-bottom: 20px;">
            <input type="hidden" name="action" value="reboot_now">
            <button type="submit" class="btn-danger">Reboot Now</button>
        </form>
        <form action="index.php" method="post">
            <input type="hidden" name="action" value="reboot_scheduled">
            <input type="time" name="reboot_time" required>
            <button type="submit">Schedule Reboot</button>
        </form>
    </div>
</div>
</body>
</html>
EOF

chown -R www-data:www-data /var/www/html/

# Inject custom minimal rules into Nginx routing configurations
cat << 'EOF' > /etc/nginx/sites-available/default
server {
    listen 80 default_server;
    listen [::]:80 default_server;
    root /var/www/html;
    index index.php index.html;
    server_name _;
    client_max_body_size 4200M;
    location / { try_files $uri $uri/ =404; }
    location ~ \.php$ {
        include snippets/fastcgi-php.conf;
        fastcgi_pass unix:/run/php/php-fpm.sock;
        fastcgi_read_timeout 600s;
    }
}
EOF

# Adjust PHP engine configurations
PHP_INI_FILE=\$(ls /etc/php/*/fpm/php.ini | head -n 1)
if [ -f "\$PHP_INI_FILE" ]; then
    sed -i 's/upload_max_filesize =.*/upload_max_filesize = 4100M/' "\$PHP_INI_FILE"
    sed -i 's/post_max_size =.*/post_max_size = 4150M/' "\$PHP_INI_FILE"
    sed -i 's/max_execution_time =.*/max_execution_time = 600/' "\$PHP_INI_FILE"
    sed -i 's/memory_limit =.*/memory_limit = 512M/' "\$PHP_INI_FILE"
fi

systemctl restart nginx
systemctl restart php*-fpm
udevadm control --reload-rules && udevadm trigger

echo "[+] VULCANO script execution completed successfully!"
sleep 3
reboot