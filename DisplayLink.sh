#!/usr/bin/env bash

# Interpreter setup
set -Eeuo pipefail

# Display setup banner
echo "=== DisplayLink on SteamOS / Neptune Setup ==="
echo

# Conduct environment checks
if (( EUID == 0 )); then
    echo "Do not run this script as root; run it as a regular user with sudo access." >&2
    exit 1
fi

if ! command -v steamos-readonly >/dev/null 2>&1; then
    echo "This does not appear to be SteamOS."
    exit 1
fi

if ! command -v pacman >/dev/null 2>&1; then
    echo "Pacman was not found; this does not appear to be a supported SteamOS environment." >&2
    exit 1
fi

# Expected-kernel policy: this installer targets SteamOS Neptune kernels.
# The running release must contain a Neptune variant, and the matching
# linux-neptune-<variant> package must already be installed.
KERNEL_RELEASE="$(uname -r)"
echo "Running kernel: $KERNEL_RELEASE"

if [[ "$KERNEL_RELEASE" =~ ^([0-9]+\.[0-9]+)\. ]]; then
    KERNEL_VERSION="${BASH_REMATCH[1]}"
else
    echo "Could not determine the Linux major.minor version from the running kernel." >&2
    exit 1
fi

if [[ "$KERNEL_RELEASE" =~ -neptune-([0-9]+)- ]]; then
    KERNEL_VARIANT="${BASH_REMATCH[1]}"
else
    echo "Unexpected kernel: this installer requires a SteamOS Neptune kernel." >&2
    exit 1
fi

KERNEL_PKG="linux-neptune-${KERNEL_VARIANT}"
if ! KERNEL_PACKAGE_INFO="$(pacman -Q "$KERNEL_PKG" 2>/dev/null)"; then
    echo "Expected kernel package '$KERNEL_PKG' is not installed." >&2
    exit 1
fi

KERNEL_PACKAGE_VERSION="${KERNEL_PACKAGE_INFO#"$KERNEL_PKG "}"
KERNEL_HEADERS_PKG="${KERNEL_PKG}-headers"
KERNEL_MODULES_DIR="/usr/lib/modules/$KERNEL_RELEASE"
if [[ ! -d "$KERNEL_MODULES_DIR" || ! -f "$KERNEL_MODULES_DIR/modules.builtin" ]]; then
    echo "The module tree for running kernel '$KERNEL_RELEASE' was not found." >&2
    exit 1
fi

if ! KERNEL_MODULES_OWNER_INFO="$(pacman -Qo "$KERNEL_MODULES_DIR/modules.builtin" 2>/dev/null)"; then
    echo "Could not determine which package owns the running kernel's module tree." >&2
    exit 1
fi
if [[ "$KERNEL_MODULES_OWNER_INFO" != *" is owned by $KERNEL_PKG "* ]]; then
    echo "Running kernel module tree is not owned by expected package '$KERNEL_PKG':" >&2
    echo "$KERNEL_MODULES_OWNER_INFO" >&2
    exit 1
fi

echo "Verified expected kernel package: $KERNEL_PACKAGE_INFO"
echo "Verified running kernel module tree: $KERNEL_MODULES_OWNER_INFO"

WORKDIR="$HOME/DisplayLink-install"
if [[ -e "$WORKDIR" || -L "$WORKDIR" ]]; then
    echo "Persistent working directory already exists; review it before rerunning: $WORKDIR" >&2
    exit 1
fi

# Stop before making changes if a conflicting DisplayLink/EVDI installation exists.
echo "=== Checking for existing DisplayLink/EVDI installations ==="
CONFLICTING_INSTALLATIONS=()
for package in displaylink evdi evdi-dkms; do
    if PACKAGE_INFO="$(pacman -Q "$package" 2>/dev/null)"; then
        CONFLICTING_INSTALLATIONS+=("$PACKAGE_INFO")
    fi
done

EVDI_LIBRARY="/usr/lib/libevdi.so.1"
if [[ -e "$EVDI_LIBRARY" || -L "$EVDI_LIBRARY" ]]; then
    if EVDI_LIBRARY_OWNER="$(pacman -Qo "$EVDI_LIBRARY" 2>/dev/null)"; then
        CONFLICTING_INSTALLATIONS+=("$EVDI_LIBRARY ($EVDI_LIBRARY_OWNER)")
    else
        CONFLICTING_INSTALLATIONS+=("$EVDI_LIBRARY (unowned)")
    fi
fi

if [[ -d /var/lib/dkms/evdi ]]; then
    CONFLICTING_INSTALLATIONS+=("/var/lib/dkms/evdi (DKMS state)")
fi
if [[ -d /sys/module/evdi ]]; then
    CONFLICTING_INSTALLATIONS+=("loaded EVDI kernel module")
fi
if systemctl is-active --quiet displaylink.service; then
    CONFLICTING_INSTALLATIONS+=("active displaylink.service")
fi

if ((${#CONFLICTING_INSTALLATIONS[@]} > 0)); then
    echo "Conflicting installations were found:" >&2
    printf '  %s\n' "${CONFLICTING_INSTALLATIONS[@]}" >&2
    echo "Resolve these conflicts manually before running this installer." >&2
    exit 1
fi

# Obtain permission to disable SteamOS read-only protections
echo "WARNING: This script will disable SteamOS read-only mode."
echo "This modifies the base operating system and may be overwritten by SteamOS updates."
echo

read -r -p "Type Y to continue: " CONFIRM </dev/tty

if [ "$CONFIRM" != "Y" ]; then
    echo "Aborted."
    exit 0
fi

# Disable SteamOS read-only protections
echo "=== Disabling SteamOS read-only mode ==="
sudo steamos-readonly disable
READONLY_DISABLED=true

# Restore read-only protection on every exit once it has been disabled.
restore_readonly() {
    local exit_status=$?
    trap - EXIT

    if [[ "${READONLY_DISABLED:-false}" == "true" ]]; then
        set +e
        echo
        echo "=== Restoring SteamOS read-only mode ==="
        if sudo steamos-readonly enable; then
            READONLY_DISABLED=false
            verify_readonly
        else
            echo "WARNING: Failed to re-enable SteamOS read-only mode." >&2
        fi
        set -e
    fi

    exit "$exit_status"
}

verify_readonly() {
    local readonly_status=""
    local usr_options=""

    readonly_status="$(steamos-readonly status 2>&1)" || readonly_status=""
    if [[ -n "$readonly_status" ]]; then
        echo "$readonly_status"
    fi

    if findmnt -rn -o OPTIONS /usr >/dev/null 2>&1; then
        usr_options="$(findmnt -rn -o OPTIONS /usr)"
        if [[ ",$usr_options," == *",ro,"* ]]; then
            echo "Verified: /usr is mounted read-only."
            return 0
        fi
    fi

    echo "WARNING: Could not verify that /usr is mounted read-only." >&2
    return 1
}

trap restore_readonly EXIT

# Initialize Pacman's keyring only if its trust database check fails and the user approves.
echo "=== Checking pacman keyring ==="
if sudo pacman-key --check-trustdb; then
    echo "Pacman keyring check passed; no initialization is needed."
else
    echo "Pacman keyring check failed." >&2
    if ! read -r -p "Initialize and populate pacman keys? Type Y to approve: " KEY_CONFIRM </dev/tty; then
        echo "Could not read keyring-initialization approval." >&2
        exit 1
    fi
    if [[ "$KEY_CONFIRM" != "Y" ]]; then
        echo "Pacman keyring initialization was not approved; exiting." >&2
        exit 1
    fi

    echo "=== Initializing pacman keys ==="
    sudo pacman-key --init
    sudo pacman-key --populate archlinux
    sudo pacman-key --populate holo
fi

# Use existing package databases; do not refresh them independently of a system upgrade.
echo "=== Checking package databases ==="
if ! BASE_DEVEL_GROUP="$(pacman -Sgq base-devel)"; then
    echo "Unable to read the base-devel group from the current package databases." >&2
    echo "The installer will not run pacman -Sy because refreshing databases alone can cause a partial upgrade." >&2
    echo "Update SteamOS through its supported system updater, then rerun this installer." >&2
    exit 1
fi

if [[ -z "$BASE_DEVEL_GROUP" ]]; then
    echo "The base-devel group was not found in the current package databases." >&2
    echo "The installer will not refresh package databases independently of a full system upgrade." >&2
    echo "Update SteamOS through its supported system updater, then rerun this installer." >&2
    exit 1
fi
echo "Using existing package databases; no refresh will be performed."

# Check build tools and dependencies declared by the AUR package recipes.
# makepkg can resolve the recipe dependencies itself, but ask once here before installing any missing packages.
# The base-devel group is expanded so missing members can be listed and checked individually.
BUILD_PACKAGES=(
    git
    "$KERNEL_HEADERS_PKG"
    dkms
    libdrm
    pybind11
    python-setuptools
    libusb
    wget
)

mapfile -t BASE_DEVEL_PACKAGES <<< "$BASE_DEVEL_GROUP"

check_build_packages() {
    MISSING_BUILD_PACKAGES=()
    local package

    for package in "${BASE_DEVEL_PACKAGES[@]}" "${BUILD_PACKAGES[@]}"; do
        if ! pacman -Q "$package" >/dev/null 2>&1; then
            MISSING_BUILD_PACKAGES+=("$package")
        fi
    done
}

check_build_packages
INSTALL_BUILD_PACKAGES=false
if ((${#MISSING_BUILD_PACKAGES[@]} > 0)); then
    echo "The following build packages are missing:"
    printf '  %s\n' "${MISSING_BUILD_PACKAGES[@]}"
    if ! read -r -p "Install these packages? Type Y to approve: " INSTALL_CONFIRM </dev/tty; then
        echo "Could not read package-installation approval." >&2
        exit 1
    fi
    if [[ "$INSTALL_CONFIRM" != "Y" ]]; then
        echo "Package installation was not approved; exiting." >&2
        exit 1
    fi
    INSTALL_BUILD_PACKAGES=true
fi

# Install approved build dependencies and matching kernel headers.
if [[ "$INSTALL_BUILD_PACKAGES" == "true" ]]; then
    echo "=== Installing approved build packages ==="
    sudo pacman -S --needed --noconfirm "${MISSING_BUILD_PACKAGES[@]}"
fi

check_build_packages
if ((${#MISSING_BUILD_PACKAGES[@]} > 0)); then
    echo "Build package verification failed; these packages are still missing:" >&2
    printf '  %s\n' "${MISSING_BUILD_PACKAGES[@]}" >&2
    exit 1
fi
echo "Verified: required build packages are installed."

# Verify installed kernel headers match both the installed kernel package and running kernel.
if ! KERNEL_HEADERS_PACKAGE_INFO="$(pacman -Q "$KERNEL_HEADERS_PKG" 2>/dev/null)"; then
    echo "Matching kernel headers package '$KERNEL_HEADERS_PKG' is not installed." >&2
    exit 1
fi
KERNEL_HEADERS_VERSION="${KERNEL_HEADERS_PACKAGE_INFO#"$KERNEL_HEADERS_PKG "}"
if [[ "$KERNEL_HEADERS_VERSION" != "$KERNEL_PACKAGE_VERSION" ]]; then
    echo "Kernel package and headers versions do not match:" >&2
    echo "  $KERNEL_PACKAGE_INFO" >&2
    echo "  $KERNEL_HEADERS_PACKAGE_INFO" >&2
    exit 1
fi

KERNEL_BUILD_DIR="$KERNEL_MODULES_DIR/build"
if [[ ! -f "$KERNEL_BUILD_DIR/Makefile" ]]; then
    echo "Kernel headers build tree is missing for running kernel '$KERNEL_RELEASE'." >&2
    exit 1
fi
if ! HEADERS_KERNEL_RELEASE="$(make -s -C "$KERNEL_BUILD_DIR" kernelrelease)"; then
    echo "Could not determine the kernel release targeted by the installed headers." >&2
    exit 1
fi
if [[ "$HEADERS_KERNEL_RELEASE" != "$KERNEL_RELEASE" ]]; then
    echo "Installed headers target '$HEADERS_KERNEL_RELEASE', not running kernel '$KERNEL_RELEASE'." >&2
    exit 1
fi
echo "Verified matching kernel headers: $KERNEL_HEADERS_PACKAGE_INFO ($HEADERS_KERNEL_RELEASE)"

# Use the matching kernel package for the already-verified running Neptune kernel.
echo "Using kernel package: $KERNEL_PKG"

# Create a persistent working directory so build files and logs remain available for troubleshooting.
if ! mkdir -- "$WORKDIR"; then
    echo "Could not create persistent working directory: $WORKDIR" >&2
    exit 1
fi
echo "Build files will be kept in: $WORKDIR"

# Build and install EVDI DKMS
echo "=== Building and installing EVDI DKMS ==="
cd "$WORKDIR"
git clone https://aur.archlinux.org/evdi-dkms.git
cd evdi-dkms

if [[ ! -f PKGBUILD || -L PKGBUILD ]]; then
    echo "The cloned AUR recipe does not contain a regular PKGBUILD file." >&2
    exit 1
fi

echo "=== EVDI compatibility check ==="
echo "Running kernel: $KERNEL_RELEASE"
echo "Linux kernel version: $KERNEL_VERSION (SteamOS Neptune variant $KERNEL_VARIANT)"
echo "AUR recipe version and upstream source:"
if ! grep -nE '^[[:space:]]*(pkgname|pkgver|source(_[[:alnum:]_]+)?)[[:space:]]*=' PKGBUILD; then
    echo "Could not find the package version/source fields in PKGBUILD." >&2
    exit 1
fi
echo
echo "Check these upstream references before continuing:"
echo "  EVDI release notes: https://github.com/DisplayLink/evdi/releases"
echo "  EVDI kernel module documentation: https://github.com/DisplayLink/evdi/blob/main/module/README.md"
echo "Look for explicit support for Linux $KERNEL_VERSION and, ideally, SteamOS/Neptune or this exact kernel."
echo "A generic Linux $KERNEL_VERSION mention is not confirmation for this SteamOS kernel variant."
echo "If the sources do not confirm compatibility, do not proceed."
if ! read -r -p "Type Y only if you found compatibility information you trust: " EVDI_REVIEW_CONFIRM </dev/tty; then
    echo "Could not read AUR recipe review confirmation." >&2
    exit 1
fi
if [[ "$EVDI_REVIEW_CONFIRM" != "Y" ]]; then
    echo "AUR recipe review was not confirmed; exiting." >&2
    exit 1
fi

makepkg -si

# Build EVDI for the running kernel
echo "=== Building EVDI for the running kernel ==="
if ! DKMS_STATUS_BEFORE="$(dkms status)"; then
    echo "Could not read DKMS status before building EVDI." >&2
    exit 1
fi
echo "DKMS status before build:"
if [[ -n "$DKMS_STATUS_BEFORE" ]]; then
    printf '%s\n' "$DKMS_STATUS_BEFORE"
else
    echo "No DKMS modules are currently registered."
fi

sudo dkms autoinstall -k "$KERNEL_RELEASE"
sudo depmod -a "$KERNEL_RELEASE"

if ! DKMS_STATUS="$(dkms status)"; then
    echo "Could not read DKMS status after building EVDI." >&2
    exit 1
fi
printf '%s\n' "$DKMS_STATUS"
if ! printf '%s\n' "$DKMS_STATUS" |
    awk -v kernel="$KERNEL_RELEASE" '$1 ~ /^evdi\// && index($0, ", " kernel ",") && $0 ~ /: installed$/ { found=1 } END { exit !found }'; then
    echo "EVDI is not reported as installed for kernel $KERNEL_RELEASE." >&2
    exit 1
fi

if ! MODINFO_VERSION="$(modinfo -F version -k "$KERNEL_RELEASE" evdi)" ||
   ! MODINFO_VERMAGIC="$(modinfo -F vermagic -k "$KERNEL_RELEASE" evdi)" ||
   ! MODINFO_DEPENDS="$(modinfo -F depends -k "$KERNEL_RELEASE" evdi)"; then
    echo "EVDI module metadata is unavailable for kernel $KERNEL_RELEASE." >&2
    exit 1
fi
MODULE_KERNEL="${MODINFO_VERMAGIC%% *}"
if [[ "$MODULE_KERNEL" != "$KERNEL_RELEASE" ]]; then
    echo "EVDI module vermagic targets '$MODULE_KERNEL', not running kernel '$KERNEL_RELEASE'." >&2
    exit 1
fi

echo "EVDI module version: ${MODINFO_VERSION:-not specified by module}"
echo "EVDI module vermagic: $MODINFO_VERMAGIC"
echo "EVDI module dependencies: ${MODINFO_DEPENDS:-none declared}"
if ! MODPROBE_PLAN="$(sudo modprobe --dry-run --verbose evdi 2>&1)"; then
    echo "Could not resolve EVDI module dependencies:" >&2
    printf '%s\n' "$MODPROBE_PLAN" >&2
    exit 1
fi
echo "Resolved EVDI load plan (dry run):"
printf '%s\n' "$MODPROBE_PLAN"
echo "Review the version and load plan, and confirm the vermagic matches the running kernel."
if ! read -r -p "Type Y to load the EVDI kernel module: " EVDI_LOAD_CONFIRM </dev/tty; then
    echo "Could not read EVDI load confirmation." >&2
    exit 1
fi
if [[ "$EVDI_LOAD_CONFIRM" != "Y" ]]; then
    echo "EVDI module was not loaded; exiting." >&2
    exit 1
fi

# Load and verify EVDI
echo "=== Loading EVDI ==="

if ! sudo modprobe evdi; then
    echo "EVDI failed to load. Recent DKMS build output:"
    sudo find /var/lib/dkms/evdi -name make.log -print -exec tail -n 100 {} \; || true
    exit 1
fi

if [[ ! -d /sys/module/evdi ]]; then
    echo "EVDI module was loaded unsuccessfully or is not visible."
    modinfo evdi || true
    exit 1
fi

echo "EVDI successfully loaded."
if ! lsmod | awk '$1 == "evdi" { found=1 } END { exit !found }'; then
    echo "EVDI did not appear in the loaded kernel modules."
    exit 1
fi

echo "Recent kernel messages after loading EVDI:"
if ! sudo dmesg --ctime | tail -n 50; then
    echo "Could not read the kernel log; review EVDI diagnostics before continuing." >&2
fi

echo "Review the kernel messages above for EVDI errors before installing DisplayLink."
if ! read -r -p "Type Y to continue with DisplayLink installation: " DISPLAYLINK_INSTALL_CONFIRM </dev/tty; then
    echo "Could not read DisplayLink installation confirmation." >&2
    exit 1
fi
if [[ "$DISPLAYLINK_INSTALL_CONFIRM" != "Y" ]]; then
    echo "DisplayLink installation was not approved; EVDI remains loaded." >&2
    exit 1
fi

# Build and install the DisplayLink driver
echo "=== Building and installing DisplayLink ==="
cd "$WORKDIR"

git clone https://aur.archlinux.org/displaylink.git
cd displaylink

if [[ ! -f PKGBUILD || -L PKGBUILD ]]; then
    echo "The cloned DisplayLink AUR recipe does not contain a regular PKGBUILD file." >&2
    exit 1
fi

echo "=== DisplayLink AUR recipe fields ==="
if ! grep -nE '^[[:space:]]*(pkgname|pkgver|pkgrel|url|source(_[[:alnum:]_]+)?|depends(_[[:alnum:]_]+)?|makedepends(_[[:alnum:]_]+)?|optdepends(_[[:alnum:]_]+)?|install)[[:space:]]*=' PKGBUILD; then
    echo "Could not find the package version, source, and dependency fields in PKGBUILD." >&2
    exit 1
fi

echo
echo "=== Full DisplayLink PKGBUILD ==="
cat -v -- PKGBUILD

mapfile -d '' -t DISPLAYLINK_INSTALL_SCRIPTS < <(find . -maxdepth 1 -type f -name '*.install' -print0)
if ((${#DISPLAYLINK_INSTALL_SCRIPTS[@]} == 0)); then
    echo "No separate .install script was found in the AUR recipe."
else
    for install_script in "${DISPLAYLINK_INSTALL_SCRIPTS[@]}"; do
        printf '\n=== %q ===\n' "$install_script"
        cat -v -- "$install_script"
    done
fi

echo
echo "Review the recipe's package(), dependencies, and install hooks for systemd, udev, graphics, or other system changes."
echo "AUR recipe: https://aur.archlinux.org/packages/displaylink"
echo "Official DisplayLink downloads: https://www.synaptics.com/products/displaylink-graphics/downloads"
echo "If you cannot confirm the recipe is appropriate for SteamOS, do not proceed."
if ! read -r -p "Type Y after reviewing the DisplayLink recipe: " DISPLAYLINK_REVIEW_CONFIRM </dev/tty; then
    echo "Could not read DisplayLink recipe review confirmation." >&2
    exit 1
fi
if [[ "$DISPLAYLINK_REVIEW_CONFIRM" != "Y" ]]; then
    echo "DisplayLink recipe review was not confirmed; exiting." >&2
    exit 1
fi

makepkg -si

# Confirm the earlier EVDI and DisplayLink installation steps before starting the service.
echo "=== Verifying DisplayLink startup prerequisites ==="
if [[ ! -d /sys/module/evdi ]]; then
    echo "EVDI is not loaded; refusing to start DisplayLink." >&2
    exit 1
fi

if ! DISPLAYLINK_PACKAGE_INFO="$(pacman -Q displaylink 2>/dev/null)"; then
    echo "The DisplayLink package is not installed; refusing to start its service." >&2
    exit 1
fi

echo "Verified: EVDI is loaded."
echo "Verified: $DISPLAYLINK_PACKAGE_INFO"
echo "Starting the service will not enable automatic startup at boot."
if ! read -r -p "Type Y to start the DisplayLink service now: " SERVICE_START_CONFIRM </dev/tty; then
    echo "Could not read service-start confirmation." >&2
    exit 1
fi
if [[ "$SERVICE_START_CONFIRM" != "Y" ]]; then
    echo "DisplayLink service was not started; the package remains installed." >&2
    exit 1
fi

echo "=== Starting DisplayLink service ==="
sudo systemctl start displaylink.service

# Verify service operation
if ! systemctl is-active --quiet displaylink.service; then
    systemctl status displaylink.service --no-pager -l || true
    exit 1
fi

echo "DisplayLink service is active."
if ! read -r -p "Enable DisplayLink to start automatically at boot? Type Y to enable: " AUTOSTART_CONFIRM </dev/tty; then
    echo "Could not read automatic-startup confirmation." >&2
    exit 1
fi
if [[ "$AUTOSTART_CONFIRM" == "Y" ]]; then
    if ! sudo systemctl enable displaylink.service; then
        echo "Could not enable DisplayLink automatic startup." >&2
        exit 1
    fi
    if ! systemctl is-enabled --quiet displaylink.service; then
        echo "DisplayLink automatic startup verification failed." >&2
        exit 1
    fi
    echo "DisplayLink will start automatically at boot."
else
    echo "Automatic-startup setting left unchanged. Use command sudo systemctl enable displaylink.service to enable it later if desired."
fi

# Restore SteamOS read-only protection
echo "=== Restoring SteamOS read-only mode ==="
sudo steamos-readonly enable
READONLY_DISABLED=false
verify_readonly

# Completion
echo
echo "=== Installation complete ==="
echo "EVDI module version: ${MODINFO_VERSION:-not specified by module}"
echo "Running kernel: $KERNEL_RELEASE"

if ! FINAL_DKMS_STATUS="$(dkms status)"; then
    echo "Could not read final DKMS status." >&2
    exit 1
fi
FINAL_EVDI_STATUS="$(printf '%s\n' "$FINAL_DKMS_STATUS" |
    awk -v kernel="$KERNEL_RELEASE" '$1 ~ /^evdi\// && index($0, ", " kernel ",") && $0 ~ /: installed$/')"
if [[ -z "$FINAL_EVDI_STATUS" ]]; then
    echo "EVDI is not reported as installed for kernel $KERNEL_RELEASE." >&2
    exit 1
fi
echo "DKMS: $FINAL_EVDI_STATUS"

if [[ ! -d /sys/module/evdi ]]; then
    echo "EVDI is no longer loaded." >&2
    exit 1
fi
echo "EVDI module: loaded"

if ! systemctl is-active --quiet displaylink.service; then
    echo "DisplayLink service is no longer active." >&2
    systemctl status displaylink.service --no-pager -l || true
    exit 1
fi
echo "DisplayLink service: active"

if AUTOSTART_STATE="$(systemctl is-enabled displaylink.service 2>&1)"; then
    :
else
    case "$AUTOSTART_STATE" in
        disabled|static|indirect|generated|transient|masked|masked-runtime|linked|linked-runtime|alias|enabled-runtime)
            ;;
        *)
            echo "Could not determine DisplayLink automatic-startup state: $AUTOSTART_STATE" >&2
            exit 1
            ;;
    esac
fi
echo "Automatic startup at boot: $AUTOSTART_STATE"
echo "Test the external display before considering a reboot."
echo

if ! read -r -p "As a final cleanup step, delete $WORKDIR? Type Y to delete: " CLEANUP_CONFIRM </dev/tty; then
    echo "Could not read cleanup confirmation; build files remain in $WORKDIR." >&2
elif [[ "$CLEANUP_CONFIRM" == "Y" ]]; then
    rm -rf -- "$WORKDIR"
    echo "Removed build directory: $WORKDIR"
else
    echo "Cleanup skipped; build files remain in $WORKDIR."
fi
