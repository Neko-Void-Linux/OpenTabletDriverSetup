#!/bin/sh
set -e

## ESTE SCRIPT DEBE SER EJECUTADO COMO USUARIO NORMAL

if [ "$(id -u)" -eq 0 ]; then
    echo "Error: este script no debe ejecutarse como root."
    echo "Ejecuta el script como usuario normal; se usará doas o sudo cuando sea necesario."
    exit 1
fi

# Detectar automáticamente doas o sudo
if command -v doas >/dev/null 2>&1; then
    ELEV="doas"
elif command -v sudo >/dev/null 2>&1; then
    ELEV="sudo"
else
    echo "Error: no se encontró ni 'doas' ni 'sudo' en el sistema."
    exit 1
fi

USER_NAME="$(id -un)"
USER_HOME="$HOME"
USER_UID="$(id -u)"
FORCE_LETSKETCH=0

if [ "$1" = "--letsketch" ]; then
    FORCE_LETSKETCH=1
fi

# Función para corregir conflicto del driver del kernel hid_letsketch (ID 6161:4d15)
fix_letsketch() {
    echo "Aplicando solución para LetSketch (6161:4d15)..."
    $ELEV rmmod hid_letsketch 2>/dev/null || true
    echo "blacklist hid_letsketch" | $ELEV tee /etc/modprobe.d/blacklist-letsketch.conf > /dev/null
    $ELEV tee /etc/udev/rules.d/71-letsketch.rules > /dev/null <<'EOF'
SUBSYSTEM=="hidraw", ATTRS{idVendor}=="6161", ATTRS{idProduct}=="4d15", MODE="0660", GROUP="input", TAG+="uaccess"
SUBSYSTEM=="usb", ATTRS{idVendor}=="6161", ATTRS{idProduct}=="4d15", MODE="0660", GROUP="input", TAG+="uaccess"
EOF
    $ELEV udevadm control --reload-rules
    $ELEV udevadm trigger
}

# 1. Obtener e instalar .NET 8.0
# La versión 10.0 no funciona con OpenTabletDriver
cd "$USER_HOME"
curl -LO https://dot.net/v1/dotnet-install.sh
bash ./dotnet-install.sh --channel 8.0
rm -f dotnet-install.sh

# 2. Agregar el directorio de .NET a la shell (evitando duplicados y expansión temprana)
if ! grep -q 'DOTNET_ROOT' "$USER_HOME/.bashrc" 2>/dev/null; then
    cat >> "$USER_HOME/.bashrc" <<'EOF'

# DotNet
export PATH="$PATH:$HOME/.dotnet"
export DOTNET_ROOT="$HOME/.dotnet"
EOF
fi

# 3. Descargar y guardar OpenTabletDriver como aplicación de usuario
mkdir -p "$USER_HOME/Applications"
cd "$USER_HOME/Applications"
rm -rf OpenTabletDriver opentabletdriver-Simple opentabletdriver-0.6.7_linux-x64_simple.tar.gz

curl -LO https://github.com/OpenTabletDriver/OpenTabletDriver/releases/download/v0.6.7/opentabletdriver-0.6.7_linux-x64_simple.tar.gz
tar xvf opentabletdriver-0.6.7_linux-x64_simple.tar.gz -C ./
mv ./opentabletdriver-Simple/bin/ ./OpenTabletDriver

# 4. Permisos, módulo uinput y reglas udev
$ELEV cp opentabletdriver-Simple/70-opentabletdriver.rules /etc/udev/rules.d/
$ELEV sv restart udevd
$ELEV usermod -aG input "$USER_NAME"
$ELEV modprobe uinput
echo "uinput" | $ELEV tee /etc/modules-load.d/uinput.conf > /dev/null

# Aplicar corrección para LetSketch si se detecta por USB o si se pasó --letsketch
if [ "$FORCE_LETSKETCH" -eq 1 ] || (command -v lsusb >/dev/null 2>&1 && lsusb | grep -qi "6161:4d15"); then
    fix_letsketch
fi

# Limpiar archivos temporales de forma segura
rm -rf opentabletdriver-0.6.7_linux-x64_simple.tar.gz opentabletdriver-Simple

# 5. Crear archivo para el menú de aplicaciones
mkdir -p "$USER_HOME/.local/share/applications"

cat > "$USER_HOME/.local/share/applications/opentabletdriver.desktop" <<EOF
[Desktop Entry]
Name=OpenTabletDriver
Comment=Open source graphics tablet driver
Exec=env PATH=$USER_HOME/.dotnet:/usr/local/bin:/usr/bin:/bin DOTNET_ROOT=$USER_HOME/.dotnet $USER_HOME/Applications/OpenTabletDriver/OpenTabletDriver.UX.Gtk
TryExec=$USER_HOME/Applications/OpenTabletDriver/OpenTabletDriver.UX.Gtk
Path=$USER_HOME/Applications/OpenTabletDriver/
Icon=input-tablet
Terminal=false
Type=Application
Categories=Utility;
StartupNotify=true
EOF

chmod 644 "$USER_HOME/.local/share/applications/opentabletdriver.desktop"

# 6. Crear y habilitar OpenTabletDriver como servicio runit
$ELEV mkdir -p /etc/sv/opentabletdriver

$ELEV tee /etc/sv/opentabletdriver/run > /dev/null <<EOF
#!/bin/sh

USER_NAME="$USER_NAME"
USER_HOME="$USER_HOME"
USER_UID="$USER_UID"

export HOME="\$USER_HOME"
export USER="\$USER_NAME"
export LOGNAME="\$USER_NAME"

export PATH="\$USER_HOME/.dotnet:/usr/local/bin:/usr/bin:/bin"
export DOTNET_ROOT="\$USER_HOME/.dotnet"
export XDG_RUNTIME_DIR="/run/user/\$USER_UID"

cd "\$USER_HOME/Applications/OpenTabletDriver" || exit 1

# runit no hereda el entorno de la sesión gráfica.
# Buscar un proceso del usuario que ya tenga DISPLAY
# o WAYLAND_DISPLAY y reutilizar su entorno gráfico.

while :; do
    FOUND=0

    for PID in \$(pgrep -u "\$USER_NAME"); do
        ENV_FILE="/proc/\$PID/environ"

        [ -r "\$ENV_FILE" ] || continue

        ENV="\$(tr '\0' '\n' < "\$ENV_FILE")"

        DISPLAY_VALUE="\$(printf '%s\n' "\$ENV" |
            sed -n 's/^DISPLAY=//p' | head -n 1)"

        WAYLAND_VALUE="\$(printf '%s\n' "\$ENV" |
            sed -n 's/^WAYLAND_DISPLAY=//p' | head -n 1)"

        if [ -n "\$DISPLAY_VALUE" ] || [ -n "\$WAYLAND_VALUE" ]; then
            [ -n "\$DISPLAY_VALUE" ] &&
                export DISPLAY="\$DISPLAY_VALUE"

            [ -n "\$WAYLAND_VALUE" ] &&
                export WAYLAND_DISPLAY="\$WAYLAND_VALUE"

            XAUTHORITY_VALUE="\$(printf '%s\n' "\$ENV" |
                sed -n 's/^XAUTHORITY=//p' | head -n 1)"

            DBUS_VALUE="\$(printf '%s\n' "\$ENV" |
                sed -n 's/^DBUS_SESSION_BUS_ADDRESS=//p' | head -n 1)"

            XDG_SESSION_TYPE_VALUE="\$(printf '%s\n' "\$ENV" |
                sed -n 's/^XDG_SESSION_TYPE=//p' | head -n 1)"

            [ -n "\$XAUTHORITY_VALUE" ] &&
                export XAUTHORITY="\$XAUTHORITY_VALUE"

            [ -n "\$DBUS_VALUE" ] &&
                export DBUS_SESSION_BUS_ADDRESS="\$DBUS_VALUE"

            [ -n "\$XDG_SESSION_TYPE_VALUE" ] &&
                export XDG_SESSION_TYPE="\$XDG_SESSION_TYPE_VALUE"

            FOUND=1
            break
        fi
    done

    [ "\$FOUND" -eq 1 ] && break

    sleep 2
done

exec chpst -u "\$USER_NAME" ./OpenTabletDriver.Daemon
EOF

$ELEV chmod +x /etc/sv/opentabletdriver/run
$ELEV ln -sf /etc/sv/opentabletdriver /var/service/
