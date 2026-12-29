#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Optional installer for curated tablet Flatpaks (Flathub, ARM64) and verified
# GNOME 50 extensions tuned for the Galaxy Tab S9 Wi-Fi (SM-X710).
#
# Usage:
#   gts9wifi-install-tablet-extras [OPTIONS]
#
# Options:
#   --list         Show the curated extensions and Flatpaks and exit
#   --extensions   Install & enable verified GNOME 50 tablet extensions
#                  (Quick Settings Audio Panel, Clipboard Indicator,
#                  Just Perfection, Blur my Shell with Static blur preset)
#   --flatpaks     Install core tablet Flatpaks from Flathub
#                  (Rnote, Foliate, LocalSend, Flatseal, Extension Manager,
#                  Mission Center)
#   --drawing      Also include S Pen art/annotation Flatpaks (Krita, Xournal++)
#   --comics       Also include manga/comic reader Flatpak (Komikku)
#   --all          Install --extensions, --flatpaks, --drawing, and --comics
#   --mesa-fresh   Opt-in: upgrade Mesa (Turnip/Freedreno) via ppa:kisak/kisak-mesa
#   --dry-run      Print planned actions without installing anything
#   -h, --help     Show this help
set -euo pipefail

DO_LIST=0
DO_EXTENSIONS=0
DO_FLATPAKS=0
DO_DRAWING=0
DO_COMICS=0
DO_MESA_FRESH=0
DRY_RUN=0

# Format: "pk|uuid|label|description"
EXTENSIONS=(
	"5940|quick-settings-audio-panel@rayzeq.github.io|Quick Settings Audio Panel|Per-app volume sliders & media controls in Quick Settings"
	"779|clipboard-indicator@tudmotu.com|Clipboard Indicator|Tap-friendly clipboard history menu in the top bar"
	"3843|just-perfection-desktop@just-perfection|Just Perfection|Compact top bar, hot-corner toggle, and animation tuning"
	"3193|blur-my-shell@aunetx|Blur my Shell|OLED frosted blur (pre-configured with 120 Hz-friendly Static blur)"
)

# Format: "app_id|label|description"
CORE_FLATPAKS=(
	"com.github.flxzt.rnote|Rnote|S Pen handwritten notes, sketching, and PDF markup"
	"com.github.johnfactotum.Foliate|Foliate|Touch-friendly e-book / EPUB reader with dark OLED mode"
	"org.localsend.localsend_app|LocalSend|AirDrop / Quick Share file transfer over Wi-Fi"
	"com.github.tchx84.Flatseal|Flatseal|Touch-friendly Flatpak permissions manager"
	"com.mattjakeman.ExtensionManager|Extension Manager|Browse, install, and configure GNOME Shell extensions"
	"io.missioncenter.MissionCenter|Mission Center|Modern CPU, GPU, memory, and battery monitor"
)

DRAWING_FLATPAKS=(
	"org.kde.krita|Krita|Pro digital painting with Wacom S Pen pressure & tilt"
	"com.github.xournalpp.xournalpp|Xournal++|Classic handwritten PDF annotation & notebook app"
)

COMICS_FLATPAKS=(
	"info.febvre.Komikku|Komikku|Touch-first manga and comic reader"
)

usage() {
	sed -n '3,22p' "$0" | sed 's/^# \{0,1\}//'
}

print_list() {
	echo "== Verified GNOME 50 tablet extensions (--extensions)"
	for entry in "${EXTENSIONS[@]}"; do
		IFS='|' read -r _ uuid label desc <<< "$entry"
		printf "  %-28s %s (%s)\n" "$label" "$desc" "$uuid"
	done
	echo ""
	echo "== Core ARM64 tablet Flatpaks (--flatpaks)"
	for entry in "${CORE_FLATPAKS[@]}"; do
		IFS='|' read -r app_id label desc <<< "$entry"
		printf "  %-28s %s (%s)\n" "$label" "$desc" "$app_id"
	done
	echo ""
	echo "== S Pen art & annotation Flatpaks (--drawing)"
	for entry in "${DRAWING_FLATPAKS[@]}"; do
		IFS='|' read -r app_id label desc <<< "$entry"
		printf "  %-28s %s (%s)\n" "$label" "$desc" "$app_id"
	done
	echo ""
	echo "== Comics & manga Flatpak (--comics)"
	for entry in "${COMICS_FLATPAKS[@]}"; do
		IFS='|' read -r app_id label desc <<< "$entry"
		printf "  %-28s %s (%s)\n" "$label" "$desc" "$app_id"
	done
	echo ""
	echo "== Opt-in graphics driver upgrade (--mesa-fresh)"
	printf "  %-28s %s\n" "kisak-mesa fresh PPA" "Upgrades Ubuntu 26.04 Mesa 26.0 -> 26.3+ (newer Adreno 740 Turnip/Freedreno)"
}

while [ $# -gt 0 ]; do
	case "$1" in
		--list) DO_LIST=1; shift ;;
		--extensions) DO_EXTENSIONS=1; shift ;;
		--flatpaks) DO_FLATPAKS=1; shift ;;
		--drawing) DO_DRAWING=1; shift ;;
		--comics) DO_COMICS=1; shift ;;
		--all) DO_EXTENSIONS=1; DO_FLATPAKS=1; DO_DRAWING=1; DO_COMICS=1; shift ;;
		--mesa-fresh) DO_MESA_FRESH=1; shift ;;
		--dry-run) DRY_RUN=1; shift ;;
		-h|--help) usage; exit 0 ;;
		*) echo "unknown option: $1 (try --help)" >&2; exit 2 ;;
	esac
done

if [ "$DO_LIST" -eq 1 ]; then
	print_list
	exit 0
fi

if [ "$DO_EXTENSIONS" -eq 0 ] && [ "$DO_FLATPAKS" -eq 0 ] && [ "$DO_DRAWING" -eq 0 ] && [ "$DO_COMICS" -eq 0 ] && [ "$DO_MESA_FRESH" -eq 0 ]; then
	usage
	exit 0
fi

# Connect to the active user D-Bus session when invoked over SSH.
if [ -z "${DBUS_SESSION_BUS_ADDRESS:-}" ] && [ -S "/run/user/$(id -u)/bus" ]; then
	export XDG_RUNTIME_DIR="/run/user/$(id -u)"
	export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/$(id -u)/bus"
fi

detect_shell_major() {
	local raw=""
	if command -v gnome-shell >/dev/null 2>&1; then
		raw=$(gnome-shell --version 2>/dev/null | grep -oE '[0-9]+' | head -1 || true)
	fi
	printf '%s\n' "${raw:-50}"
}

install_extensions() {
	local shell_ver tmp ext_base entry pk uuid label desc info_url dl_path zip_file ext_dir
	shell_ver=$(detect_shell_major)
	ext_base="${XDG_DATA_HOME:-$HOME/.local/share}/gnome-shell/extensions"
	echo "== Installing curated GNOME ${shell_ver} tablet extensions"

	if [ "$DRY_RUN" -eq 1 ]; then
		for entry in "${EXTENSIONS[@]}"; do
			IFS='|' read -r pk uuid label _ <<< "$entry"
			echo "  [dry-run] fetch & install $label ($uuid, pk=$pk, shell=$shell_ver)"
			echo "  [dry-run] gnome-extensions enable $uuid"
		done
		echo "  [dry-run] configure blur-my-shell: panel/dash static-blur=true, applications blur=false"
		return 0
	fi

	for cmd in curl python3 unzip; do
		command -v "$cmd" >/dev/null 2>&1 || { echo "missing required tool: $cmd" >&2; exit 1; }
	done

	tmp=$(mktemp -d /tmp/gts9w-ext.XXXXXX)
	trap 'rm -rf "${tmp:-}"' RETURN

	local installed_any=0
	for entry in "${EXTENSIONS[@]}"; do
		IFS='|' read -r pk uuid label _ <<< "$entry"
		info_url="https://extensions.gnome.org/extension-info/?pk=${pk}&shell_version=${shell_ver}"
		echo "-- $label ($uuid)"
		dl_path=$(curl -fsSL "$info_url" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("download_url",""))' 2>/dev/null || true)
		if [ -z "$dl_path" ]; then
			echo "   ! Skipping $label: no compatible build reported for GNOME Shell $shell_ver"
			continue
		fi
		zip_file="$tmp/${uuid}.zip"
		curl -fsSL -o "$zip_file" "https://extensions.gnome.org${dl_path}"
		ext_dir="$ext_base/$uuid"
		mkdir -p "$ext_base"
		if command -v gnome-extensions >/dev/null 2>&1 && gnome-extensions install --force "$zip_file" 2>/dev/null; then
			:
		else
			rm -rf "$ext_dir"
			mkdir -p "$ext_dir"
			unzip -oq "$zip_file" -d "$ext_dir"
		fi
		if [ -d "$ext_dir/schemas" ] && command -v glib-compile-schemas >/dev/null 2>&1; then
			glib-compile-schemas "$ext_dir/schemas"
		fi
		if command -v gnome-extensions >/dev/null 2>&1; then
			gnome-extensions enable "$uuid" 2>/dev/null || true
		fi
		installed_any=1
	done

	# Configure Blur my Shell with 120 Hz OLED-friendly Static blur defaults.
	local bms_schemas="$ext_base/blur-my-shell@aunetx/schemas"
	if [ -d "$bms_schemas" ] && command -v gsettings >/dev/null 2>&1; then
		echo "-- Applying Tab S9 Static blur preset to Blur my Shell"
		gsettings --schemadir "$bms_schemas" set org.gnome.shell.extensions.blur-my-shell.panel static-blur true 2>/dev/null || true
		gsettings --schemadir "$bms_schemas" set org.gnome.shell.extensions.blur-my-shell.dash-to-dock static-blur true 2>/dev/null || true
		gsettings --schemadir "$bms_schemas" set org.gnome.shell.extensions.blur-my-shell.applications blur false 2>/dev/null || true
	fi

	if [ "$installed_any" -eq 1 ]; then
		echo ""
		echo "Note: On Wayland, log out and back in so GNOME Shell loads newly installed extensions."
	fi
}

install_flatpaks() {
	local apps=() entry app_id
	if [ "$DO_FLATPAKS" -eq 1 ]; then
		for entry in "${CORE_FLATPAKS[@]}"; do
			IFS='|' read -r app_id _ _ <<< "$entry"
			apps+=("$app_id")
		done
	fi
	if [ "$DO_DRAWING" -eq 1 ]; then
		for entry in "${DRAWING_FLATPAKS[@]}"; do
			IFS='|' read -r app_id _ _ <<< "$entry"
			apps+=("$app_id")
		done
	fi
	if [ "$DO_COMICS" -eq 1 ]; then
		for entry in "${COMICS_FLATPAKS[@]}"; do
			IFS='|' read -r app_id _ _ <<< "$entry"
			apps+=("$app_id")
		done
	fi
	[ "${#apps[@]}" -gt 0 ] || return 0

	echo "== Installing curated tablet Flatpaks (${#apps[@]} apps)"
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "  [dry-run] flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo"
		echo "  [dry-run] flatpak install --user -y flathub ${apps[*]}"
		return 0
	fi

	if ! command -v flatpak >/dev/null 2>&1; then
		echo "-- Installing flatpak package via apt"
		sudo apt-get update -qq && sudo apt-get install -y flatpak gnome-software-plugin-flatpak
	fi

	# Prefer --user remote so installs work smoothly both locally and over SSH without polkit prompts.
	flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
	flatpak install --user -y --noninteractive flathub "${apps[@]}"
}

install_mesa_fresh() {
	echo "== Upgrading Mesa (Turnip/Freedreno) via ppa:kisak/kisak-mesa"
	if [ "$DRY_RUN" -eq 1 ]; then
		echo "  [dry-run] sudo add-apt-repository -y ppa:kisak/kisak-mesa"
		echo "  [dry-run] sudo apt-get update && sudo apt-get upgrade -y"
		return 0
	fi
	if ! command -v add-apt-repository >/dev/null 2>&1; then
		sudo apt-get update -qq && sudo apt-get install -y software-properties-common
	fi
	sudo add-apt-repository -y ppa:kisak/kisak-mesa
	sudo apt-get update -qq
	sudo apt-get upgrade -y
	echo ""
	echo "Mesa upgraded! Reboot (or log out and back in) to use the newer Turnip/Freedreno build."
	echo "To revert later: sudo apt install -y ppa-purge && sudo ppa-purge ppa:kisak/kisak-mesa"
}

[ "$DO_EXTENSIONS" -eq 1 ] && install_extensions
install_flatpaks
[ "$DO_MESA_FRESH" -eq 1 ] && install_mesa_fresh

echo ""
echo "=============================================="
echo " Done! Curated Tab S9 tablet extras ready."
echo "=============================================="
