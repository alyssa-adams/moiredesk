#!/usr/bin/env bash
# Build, install, test, or uninstall MoireDesk on Linux (X11).
# Usage:
#   ./linux/install.sh              # install venv, launchers, autostart, Cinnamon screensaver (if present), and start
#   ./linux/install.sh install [--no-screensaver] [--no-autostart] [--no-start]
#   ./linux/install.sh test         # render offscreen GPU verification frames to linux/build/test-out/
#   ./linux/install.sh uninstall [--purge-config]

set -euo pipefail

LINUX_DIR="$(cd "$(dirname "$0")" && pwd)"
VENV_DIR="${LINUX_DIR}/.venv"
BIN_DESK="${LINUX_DIR}/bin/moiredesk"
BIN_MELT="${LINUX_DIR}/bin/moiredesk-melt"
ICON_PATH="${LINUX_DIR}/moiredesk/icon.svg"

LOCAL_BIN="${HOME}/.local/bin"
APP_DIR="${XDG_DATA_HOME:-${HOME}/.local/share}/applications"
AUTOSTART_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/autostart"
CONFIG_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/moiredesk"
RUNTIME_DIR="${XDG_RUNTIME_DIR:-/tmp}"

CMD="${1:-install}"
if [[ "${CMD}" == "install" || "${CMD}" == "uninstall" || "${CMD}" == "test" || "${CMD}" == "-h" || "${CMD}" == "--help" ]]; then
    shift || true
else
    CMD="install"
fi

WIRE_SAVER=1
ENABLE_AUTOSTART=1
START_APP=1
PURGE_CONFIG=0

for arg in "$@"; do
    case "${arg}" in
        --no-screensaver) WIRE_SAVER=0 ;;
        --no-autostart)   ENABLE_AUTOSTART=0 ;;
        --no-start)       START_APP=0 ;;
        --purge-config)   PURGE_CONFIG=1 ;;
        -h|--help)        CMD="--help" ;;
        *)
            echo "Unknown option: ${arg}" >&2
            exit 1
            ;;
    esac
done

usage() {
    cat <<'EOF'
MoireDesk Linux installer (X11 / OpenGL 3.3)

Usage:
  ./linux/install.sh [install] [options]
  ./linux/install.sh test
  ./linux/install.sh uninstall [--purge-config]

Install options:
  --no-screensaver   Do not set Cinnamon's custom-screensaver-command
  --no-autostart     Do not add ~/.config/autostart/moiredesk.desktop
  --no-start         Install everything without launching MoireDesk now

Uninstall options:
  --purge-config     Also delete ~/.config/moiredesk
EOF
}

stop_daemon() {
    if command -v systemctl >/dev/null 2>&1; then
        systemctl --user stop moiredesk.service moiredesk-live.service >/dev/null 2>&1 || true
    fi
    local pid_file
    for pid_file in "${RUNTIME_DIR}/moiredesk-daemon.pid" "/tmp/moiredesk-daemon.pid"; do
        if [[ -f "${pid_file}" ]]; then
            local pid
            pid="$(cat "${pid_file}" 2>/dev/null || true)"
            if [[ -n "${pid}" ]] && kill -0 "${pid}" 2>/dev/null; then
                kill -TERM "${pid}" 2>/dev/null || true
                for _ in $(seq 1 20); do
                    kill -0 "${pid}" 2>/dev/null || break
                    sleep 0.1
                done
            fi
        fi
    done
}

check_system_deps() {
    if ! command -v python3 >/dev/null 2>&1; then
        echo "Error: python3 is required." >&2
        exit 1
    fi

    local missing
    missing="$(python3 - <<'PY'
missing = []
try:
    import gi
    gi.require_version("Gtk", "3.0")
    gi.require_version("Gdk", "3.0")
    from gi.repository import Gtk, Gdk  # noqa: F401
except Exception:
    missing.append("GTK3 / PyGObject (gi)")
for mod, label in [("cairo", "pycairo"), ("Xlib", "python-xlib"), ("PIL", "Pillow")]:
    try:
        __import__(mod)
    except Exception:
        missing.append(label)
if missing:
    print(", ".join(missing))
PY
)"
    if [[ -n "${missing}" ]]; then
        cat >&2 <<EOF
Missing system Python packages: ${missing}

Install them with your package manager first:
  Debian / Ubuntu / Linux Mint:
    sudo apt install python3-venv python3-gi python3-gi-cairo gir1.2-gtk-3.0 python3-xlib python3-pil
    # Optional (native Cinnamon tray icon):
    sudo apt install gir1.2-xapp-1.0

  Fedora:
    sudo dnf install python3-gobject python3-cairo gtk3 python3-xlib python3-pillow

  Arch Linux:
    sudo pacman -S python-gobject python-cairo gtk3 python-xlib python-pillow
EOF
        exit 1
    fi

    if ! python3 -m venv --help >/dev/null 2>&1; then
        echo "Error: python3-venv is missing. Install python3-venv and re-run." >&2
        exit 1
    fi
}

setup_venv() {
    if [[ ! -x "${VENV_DIR}/bin/python" ]]; then
        echo "Creating Python virtual environment in ${VENV_DIR}..."
        python3 -m venv --system-site-packages "${VENV_DIR}"
    fi
    if ! "${VENV_DIR}/bin/python" -c "import OpenGL, numpy" >/dev/null 2>&1; then
        echo "Installing Python GPU dependencies (PyOpenGL, numpy)..."
        "${VENV_DIR}/bin/pip" install -q -r "${LINUX_DIR}/requirements.txt"
    fi
    chmod +x "${BIN_DESK}" "${BIN_MELT}"
}

write_desktop_entry() {
    local dest="$1"
    local autostart="$2"
    mkdir -p "$(dirname "${dest}")"
    {
        echo "[Desktop Entry]"
        echo "Type=Application"
        echo "Name=MoireDesk"
        echo "Comment=Interactive Boulder Opal & Colour Moiré desktop wallpaper and Melt screensaver"
        echo "Exec=${BIN_DESK}"
        echo "Icon=${ICON_PATH}"
        echo "Terminal=false"
        echo "Categories=Utility;DesktopSettings;"
        if [[ "${autostart}" == "1" ]]; then
            echo "X-GNOME-Autostart-enabled=true"
            echo "X-GNOME-Autostart-Delay=2"
        fi
    } > "${dest}"
}

do_install() {
    if [[ "${XDG_SESSION_TYPE:-x11}" == "wayland" ]]; then
        echo "Warning: XDG_SESSION_TYPE=wayland detected. MoireDesk Linux targets X11 sessions;" >&2
        echo "desktop stacking and full-screen capture may not work on native Wayland." >&2
    fi

    check_system_deps
    setup_venv

    mkdir -p "${LOCAL_BIN}"
    ln -sf "${BIN_DESK}" "${LOCAL_BIN}/moiredesk"
    ln -sf "${BIN_MELT}" "${LOCAL_BIN}/moiredesk-melt"
    echo "Linked launchers into ${LOCAL_BIN}/moiredesk and ${LOCAL_BIN}/moiredesk-melt"

    write_desktop_entry "${APP_DIR}/moiredesk.desktop" 0
    echo "Installed application entry: ${APP_DIR}/moiredesk.desktop"

    if [[ "${ENABLE_AUTOSTART}" == "1" ]]; then
        write_desktop_entry "${AUTOSTART_DIR}/moiredesk.desktop" 1
        echo "Enabled login autostart: ${AUTOSTART_DIR}/moiredesk.desktop"
    fi

    if [[ "${WIRE_SAVER}" == "1" ]] && command -v gsettings >/dev/null 2>&1; then
        if gsettings writable org.cinnamon.desktop.screensaver custom-screensaver-command >/dev/null 2>&1; then
            gsettings set org.cinnamon.desktop.screensaver custom-screensaver-command "${BIN_MELT}"
            echo "Wired Cinnamon screensaver -> ${BIN_MELT}"
            echo "  (Note: Cinnamon custom-screensaver-command bypasses password lock; reset with:"
            echo "   gsettings reset org.cinnamon.desktop.screensaver custom-screensaver-command)"
        fi
    fi

    if [[ "${START_APP}" == "1" ]]; then
        stop_daemon
        if [[ -n "${DISPLAY:-}" ]]; then
            local xauth="${XAUTHORITY:-${HOME}/.Xauthority}"
            local dbus_addr="${DBUS_SESSION_BUS_ADDRESS:-unix:path=${RUNTIME_DIR}/bus}"
            if command -v systemd-run >/dev/null 2>&1 && systemctl --user status >/dev/null 2>&1; then
                systemd-run --user --unit=moiredesk --collect --quiet \
                    --setenv="DISPLAY=${DISPLAY}" \
                    --setenv="XAUTHORITY=${xauth}" \
                    --setenv="XDG_RUNTIME_DIR=${RUNTIME_DIR}" \
                    --setenv="DBUS_SESSION_BUS_ADDRESS=${dbus_addr}" \
                    --setenv="XDG_CURRENT_DESKTOP=${XDG_CURRENT_DESKTOP:-}" \
                    "${BIN_DESK}"
                sleep 1.5
                echo "Started MoireDesk via systemd user service (moiredesk.service)."
            else
                nohup "${BIN_DESK}" >/tmp/moiredesk.log 2>&1 </dev/null &
                sleep 1
                echo "Started MoireDesk (log: /tmp/moiredesk.log)."
            fi
        else
            echo "DISPLAY is not set — skipping live launch. Start with: ${BIN_DESK}"
        fi
    fi

    echo "Done! Look for the hexagon-grid icon in your system tray."
}

do_test() {
    check_system_deps
    setup_venv
    local out_dir="${LINUX_DIR}/build/test-out"
    mkdir -p "${out_dir}"
    echo "Rendering Boulder Opal, Colour Moiré, and Melt verification frames into ${out_dir}..."
    "${BIN_DESK}" --dump-boulder "${out_dir}/boulder-opal.png" --size 1920x1080
    "${BIN_DESK}" --dump-moire "${out_dir}/moire.png" --size 1920x1080
    "${BIN_MELT}" --dump 0,12 --demo --size 1920x1080 --out "${out_dir}"
    echo "All GPU verification frames rendered successfully:"
    ls -lh "${out_dir}"/*.png
}

do_uninstall() {
    stop_daemon
    rm -f "${LOCAL_BIN}/moiredesk" "${LOCAL_BIN}/moiredesk-melt"
    rm -f "${APP_DIR}/moiredesk.desktop" "${AUTOSTART_DIR}/moiredesk.desktop"

    if command -v gsettings >/dev/null 2>&1; then
        local cur
        cur="$(gsettings get org.cinnamon.desktop.screensaver custom-screensaver-command 2>/dev/null || true)"
        if [[ "${cur}" == *"moiredesk-melt"* ]]; then
            gsettings reset org.cinnamon.desktop.screensaver custom-screensaver-command
            echo "Reset Cinnamon custom-screensaver-command to default."
        fi
    fi

    if [[ "${PURGE_CONFIG}" == "1" ]]; then
        rm -rf "${CONFIG_DIR}"
        echo "Removed ${CONFIG_DIR}."
    fi

    echo "MoireDesk Linux uninstalled (source tree left intact at ${LINUX_DIR})."
}

case "${CMD}" in
    install)   do_install ;;
    test)      do_test ;;
    uninstall) do_uninstall ;;
    --help|-h) usage ;;
esac
