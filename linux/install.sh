```bash
#!/usr/bin/env bash

# Minecraft Paper Server Tools
# Linux installer
#
# This installer is designed to work when downloaded directly with:
#
#   curl -fsSL https://raw.githubusercontent.com/TheOR3O/minecraft-server-tools/main/linux/install.sh | bash
#
# Interactive input is deliberately read from /dev/tty so piping the
# installer through curl does not break menus or prompts.

set -Eeuo pipefail

VERSION="2.2.0"
PROJECT_NAME="minecraft-server-tools"
PROJECT_URL="https://github.com/TheOR3O/minecraft-server-tools"

# Paper's Downloads Service API.
PAPER_API="https://fill.papermc.io/v3"

# Paper requires an identifiable User-Agent for API requests.
USER_AGENT="${PROJECT_NAME}/${VERSION} (${PROJECT_URL})"

CURRENT_USER="$(id -un)"
HOME_DIR="${HOME:-$(getent passwd "$CURRENT_USER" | cut -d: -f6)}"

SERVER_DIR=""
MINECRAFT_VERSION=""
PAPER_BUILD=""
PAPER_URL=""
PAPER_SHA256=""

MAX_RAM_GB=""
INITIAL_RAM_GB=""

PACKAGE_MANAGER=""
APT_UPDATED=false

TEMP_DIR=""

# When the script is downloaded using curl | bash, stdin contains the
# installer itself rather than the keyboard. Redirect stdin to the real
# terminal so every read command remains interactive.
if [[ -r /dev/tty ]]; then
    exec </dev/tty
else
    echo "ERROR: No interactive terminal was found."
    echo
    echo "Please run this installer from an interactive terminal."
    exit 1
fi

cleanup() {
    # Remove temporary files if the installer exits unexpectedly.
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf "$TEMP_DIR"
    fi
}

trap cleanup EXIT

error() {
    # Print an error and terminate the installer.
    echo
    echo "ERROR: $*" >&2
    echo
    exit 1
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

pause() {
    # Wait for the user before continuing.
    echo
    read -r -p "Press Enter to continue..." _
}

yes_no() {
    # Ask a yes/no question.
    #
    # The second argument controls the default:
    #   yes -> Enter means yes
    #   no  -> Enter means no
    local question="$1"
    local default="$2"
    local answer

    if [[ "$default" == "yes" ]]; then
        read -r -p "$question [Y/n]: " answer
        answer="${answer:-y}"
    else
        read -r -p "$question [y/N]: " answer
        answer="${answer:-n}"
    fi

    case "${answer,,}" in
        y|yes)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

print_header() {
    echo
    echo "$1"
    echo
}

detect_package_manager() {
    # Detect the package manager used by the Linux distribution.
    if command_exists apt-get; then
        PACKAGE_MANAGER="apt"
    elif command_exists dnf; then
        PACKAGE_MANAGER="dnf"
    elif command_exists yum; then
        PACKAGE_MANAGER="yum"
    elif command_exists pacman; then
        PACKAGE_MANAGER="pacman"
    elif command_exists zypper; then
        PACKAGE_MANAGER="zypper"
    else
        error "Unsupported Linux distribution. No supported package manager was found."
    fi
}

check_sudo() {
    # The installer needs administrator privileges to install missing
    # dependencies or Java.
    if ! command_exists sudo; then
        error "sudo is required but was not found."
    fi

    sudo -v || error "Could not obtain sudo privileges."
}

apt_update_once() {
    # Avoid running apt update repeatedly during one installation.
    if [[ "$APT_UPDATED" == true ]]; then
        return
    fi

    echo "Updating package lists..."

    sudo apt-get update -qq

    APT_UPDATED=true
}

install_packages() {
    # Install packages using whichever package manager was detected.
    case "$PACKAGE_MANAGER" in
        apt)
            apt_update_once
            sudo DEBIAN_FRONTEND=noninteractive apt-get install -y "$@"
            ;;

        dnf)
            sudo dnf install -y "$@"
            ;;

        yum)
            sudo yum install -y "$@"
            ;;

        pacman)
            sudo pacman -Sy --noconfirm "$@"
            ;;

        zypper)
            sudo zypper --non-interactive install "$@"
            ;;
    esac
}

install_dependencies() {
    # These tools are used by the installer and management scripts.
    local missing=()

    command_exists curl || missing+=("curl")
    command_exists jq || missing+=("jq")
    command_exists screen || missing+=("screen")
    command_exists sha256sum || missing+=("coreutils")

    if [[ "${#missing[@]}" -eq 0 ]]; then
        return
    fi

    print_header "Installing required tools"

    echo "The following required tools are missing:"
    printf '  %s\n' "${missing[@]}"
    echo

    install_packages "${missing[@]}"
}

get_java_major() {
    # Return only the Java major version.
    #
    # Examples:
    #   21.0.11 -> 21
    #   25.0.1  -> 25
    if ! command_exists java; then
        echo "0"
        return
    fi

    local version

    version="$(java -version 2>&1 || true)"

    if [[ "$version" =~ version[[:space:]]\"([0-9]+) ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi

    echo "0"
}

get_java_version() {
    # Return the complete Java version string.
    if ! command_exists java; then
        echo "Not installed"
        return
    fi

    java -version 2>&1 |
        sed -n '1s/.*version "\([^"]*\)".*/\1/p'
}

required_java() {
    # Determine the Java version required by the selected Minecraft version.
    #
    # Modern Paper versions use:
    #   Minecraft 1.20.x - 1.21.x -> Java 21
    #   Minecraft 26.x+            -> Java 25
    #
    # Older versions are also handled where practical.
    local version="$1"

    if [[ "$version" =~ ^26\. ]]; then
        echo "25"
    elif [[ "$version" =~ ^1\.20|^1\.21 ]]; then
        echo "21"
    elif [[ "$version" =~ ^1\.17|^1\.18|^1\.19 ]]; then
        echo "17"
    elif [[ "$version" == "1.16.5" ]]; then
        echo "16"
    elif [[ "$version" =~ ^1\.12|^1\.13|^1\.14|^1\.15 ]]; then
        echo "11"
    else
        echo "8"
    fi
}

apt_java_package() {
    # Return the Debian package corresponding to the required Java major.
    local major="$1"

    case "$major" in
        17)
            echo "openjdk-17-jre"
            ;;

        21)
            echo "openjdk-21-jre"
            ;;

        25)
            if apt-cache show openjdk-25-jre >/dev/null 2>&1; then
                echo "openjdk-25-jre"
            else
                echo ""
            fi
            ;;

        *)
            echo ""
            ;;
    esac
}

update_existing_java() {
    # If the correct Java major version is already installed, update its
    # package instead of reinstalling Java from scratch.
    local major="$1"

    case "$PACKAGE_MANAGER" in
        apt)
            local package

            package="$(apt_java_package "$major")"

            if [[ -z "$package" ]]; then
                return 1
            fi

            if ! dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
                grep -q "install ok installed"
            then
                return 1
            fi

            local before
            before="$(get_java_version)"

            echo
            echo "Java $major detected."
            echo "Current version: $before"
            echo "Checking for updates..."

            apt_update_once

            sudo DEBIAN_FRONTEND=noninteractive \
                apt-get install \
                --only-upgrade \
                -y \
                "$package"

            local after
            after="$(get_java_version)"

            echo

            if [[ "$before" == "$after" ]]; then
                echo "Java is already up to date."
            else
                echo "Java updated:"
                echo "  $before -> $after"
            fi

            return 0
            ;;

        dnf)
            sudo dnf upgrade -y
            return 0
            ;;

        yum)
            sudo yum update -y
            return 0
            ;;

        pacman)
            sudo pacman -Syu --noconfirm
            return 0
            ;;

        zypper)
            sudo zypper --non-interactive update
            return 0
            ;;
    esac

    return 1
}

install_java() {
    # Install the Java major required by the selected Paper version.
    local major="$1"

    print_header "Installing Java $major"

    case "$PACKAGE_MANAGER" in
        apt)
            case "$major" in
                17)
                    apt_update_once
                    sudo DEBIAN_FRONTEND=noninteractive \
                        apt-get install -y openjdk-17-jre
                    ;;

                21)
                    apt_update_once
                    sudo DEBIAN_FRONTEND=noninteractive \
                        apt-get install -y openjdk-21-jre
                    ;;

                25)
                    if apt-cache show openjdk-25-jre >/dev/null 2>&1; then
                        apt_update_once
                        sudo DEBIAN_FRONTEND=noninteractive \
                            apt-get install -y openjdk-25-jre
                    else
                        install_corretto_25
                    fi
                    ;;

                *)
                    error "Automatic installation of Java $major is not supported."
                    ;;
            esac
            ;;

        pacman)
            case "$major" in
                17)
                    sudo pacman -S --noconfirm jre17-openjdk
                    ;;

                21)
                    sudo pacman -S --noconfirm jre21-openjdk
                    ;;

                25)
                    sudo pacman -S --noconfirm jre-openjdk
                    ;;

                *)
                    error "Automatic Java $major installation is not supported."
                    ;;
            esac
            ;;

        dnf|yum|zypper)
            # Amazon Corretto provides a convenient Java 25 package for
            # distributions where the normal repositories do not provide
            # the required Java version.
            if [[ "$major" == "25" ]]; then
                install_corretto_25_rpm "$major"
            else
                case "$major" in
                    17)
                        install_packages java-17-openjdk
                        ;;

                    21)
                        install_packages java-21-openjdk
                        ;;

                    *)
                        error "Automatic Java $major installation is not supported."
                        ;;
                esac
            fi
            ;;
    esac
}

install_corretto_25() {
    # Install Java 25 on Debian-based systems if OpenJDK 25 is unavailable
    # from the configured repositories.
    print_header "Installing Java 25"

    echo "Installing Amazon Corretto Java 25..."

    install_packages ca-certificates gnupg wget

    sudo mkdir -p /usr/share/keyrings

    wget -qO- \
        https://apt.corretto.aws/corretto.key |
        sudo gpg \
            --dearmor \
            --yes \
            -o /usr/share/keyrings/corretto-keyring.gpg

    echo \
        "deb [signed-by=/usr/share/keyrings/corretto-keyring.gpg] https://apt.corretto.aws stable main" |
        sudo tee /etc/apt/sources.list.d/corretto.list \
        >/dev/null

    sudo apt-get update -qq

    sudo DEBIAN_FRONTEND=noninteractive \
        apt-get install \
        -y \
        java-25-amazon-corretto-jdk
}

install_corretto_25_rpm() {
    # Install Amazon Corretto 25 on RPM-based distributions.
    local major="$1"

    [[ "$major" == "25" ]] ||
        error "Corretto RPM installation currently supports Java 25."

    print_header "Installing Java 25"

    install_packages ca-certificates curl

    sudo rpm \
        --import \
        https://yum.corretto.aws/corretto.key

    sudo curl \
        -fsSL \
        -o /etc/yum.repos.d/corretto.repo \
        https://yum.corretto.aws/corretto.repo

    case "$PACKAGE_MANAGER" in
        dnf)
            sudo dnf install -y java-25-amazon-corretto-devel
            ;;

        yum)
            sudo yum install -y java-25-amazon-corretto-devel
            ;;

        zypper)
            sudo zypper --non-interactive refresh
            sudo zypper --non-interactive install java-25-amazon-corretto-devel
            ;;
    esac
}

ensure_java() {
    # Make sure the selected Minecraft version has a compatible Java runtime.
    local required="$1"
    local installed

    installed="$(get_java_major)"

    echo
    echo "Required Java: $required"

    if (( installed == required )); then
        # The correct Java major is already installed.
        # Update it rather than reinstalling it.
        if ! update_existing_java "$required"; then
            echo "Java $required detected:"
            echo "  $(get_java_version)"
        fi

        return
    fi

    if (( installed > 0 )); then
        echo "Java $installed detected."
        echo "Java $required is required for this Minecraft version."
    else
        echo "Java is not installed."
    fi

    install_java "$required"

    installed="$(get_java_major)"

    if (( installed != required )); then
        error "Java $required could not be configured. Detected Java $installed."
    fi

    echo
    echo "Java configured successfully:"
    echo "  $(get_java_version)"
}

choose_directory() {
    print_header "Server location"

    echo "  1) ~/minecraft"
    echo "  2) ~/Minecraft"
    echo "  3) Custom directory"
    echo "  4) Current directory"
    echo

    local choice

    read -r -p "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            SERVER_DIR="$HOME_DIR/minecraft"
            ;;

        2)
            SERVER_DIR="$HOME_DIR/Minecraft"
            ;;

        3)
            read -r -p "Enter server directory: " SERVER_DIR

            [[ -n "$SERVER_DIR" ]] ||
                error "No directory was specified."

            # Expand ~/ paths.
            if [[ "$SERVER_DIR" == "~/"* ]]; then
                SERVER_DIR="$HOME_DIR/${SERVER_DIR#~/}"
            elif [[ "$SERVER_DIR" == "~" ]]; then
                SERVER_DIR="$HOME_DIR"
            # Relative paths are interpreted relative to the current directory.
            elif [[ "$SERVER_DIR" != /* ]]; then
                SERVER_DIR="$(pwd)/$SERVER_DIR"
            fi
            ;;

        4)
            SERVER_DIR="$(pwd)"
            ;;

        *)
            error "Invalid directory choice."
            ;;
    esac

    SERVER_DIR="$(realpath -m "$SERVER_DIR")"

    mkdir -p "$SERVER_DIR"
    mkdir -p "$SERVER_DIR/logs"
    mkdir -p "$SERVER_DIR/backups"

    echo
    echo "Server directory:"
    echo "  $SERVER_DIR"
}

get_paper_versions() {
    # Request Minecraft versions from Paper's current Downloads Service.
    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        --connect-timeout 10 \
        --max-time 60 \
        --retry 3 \
        --retry-delay 1 \
        --header "User-Agent: $USER_AGENT" \
        "$PAPER_API/projects/paper"
}

choose_version() {
    print_header "Paper version"

    echo "Getting available Minecraft versions..."

    local data

    data="$(get_paper_versions)" ||
        error "Could not contact Paper's downloads service."

    mapfile -t VERSIONS < <(
        printf '%s' "$data" |
            jq -r '.versions | to_entries[] | .value[]' |
            sort -V -r
    )

    [[ "${#VERSIONS[@]}" -gt 0 ]] ||
        error "Paper returned no Minecraft versions."

    echo
    echo "  1) Latest version"
    echo "  2) Choose from list"
    echo "  3) Enter manually"
    echo

    local choice

    read -r -p "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            MINECRAFT_VERSION="${VERSIONS[0]}"
            ;;

        2)
            echo
            echo "Available versions:"
            echo

            local limit="${#VERSIONS[@]}"

            # Don't flood a small terminal with hundreds of versions.
            (( limit > 40 )) && limit=40

            local i

            for ((i=0; i<limit; i++)); do
                printf "  %2d) %s\n" \
                    "$((i + 1))" \
                    "${VERSIONS[$i]}"
            done

            echo

            local selected

            read -r -p "Choose version number: " selected

            [[ "$selected" =~ ^[0-9]+$ ]] ||
                error "Invalid version number."

            (( selected >= 1 && selected <= limit )) ||
                error "Invalid version number."

            MINECRAFT_VERSION="${VERSIONS[$((selected - 1))]}"
            ;;

        3)
            read -r -p "Minecraft version: " MINECRAFT_VERSION

            [[ -n "$MINECRAFT_VERSION" ]] ||
                error "No Minecraft version entered."
            ;;

        *)
            error "Invalid version choice."
            ;;
    esac

    echo
    echo "Minecraft version: $MINECRAFT_VERSION"
}

get_build_data() {
    # Get all Paper builds for the selected Minecraft version.
    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        --connect-timeout 10 \
        --max-time 60 \
        --retry 3 \
        --retry-delay 1 \
        --header "User-Agent: $USER_AGENT" \
        "$PAPER_API/projects/paper/versions/$MINECRAFT_VERSION/builds"
}

load_build() {
    # Extract the download information for a selected Paper build.
    local data="$1"
    local build="$2"

    PAPER_BUILD="$build"

    PAPER_URL="$(
        printf '%s' "$data" |
            jq -r \
                --argjson build "$build" '
                    first(
                        .[]
                        | select(.id == $build)
                        | .downloads["server:default"].url
                    ) // empty
                '
    )"

    PAPER_SHA256="$(
        printf '%s' "$data" |
            jq -r \
                --argjson build "$build" '
                    first(
                        .[]
                        | select(.id == $build)
                        | .downloads["server:default"].checksums.sha256
                    ) // empty
                '
    )"
}

choose_build() {
    print_header "Paper build"

    echo "Finding stable Paper builds..."

    local data

    data="$(get_build_data)" ||
        error "Could not retrieve Paper builds for Minecraft $MINECRAFT_VERSION."

    mapfile -t BUILDS < <(
        printf '%s' "$data" |
            jq -r '
                map(select(.channel == "STABLE"))
                | .[].id
            '
    )

    [[ "${#BUILDS[@]}" -gt 0 ]] ||
        error "No stable Paper builds were found for Minecraft $MINECRAFT_VERSION."

    local latest="${BUILDS[0]}"

    echo
    echo "Latest stable build: $latest"
    echo

    if yes_no "Use build $latest?" "yes"; then
        load_build "$data" "$latest"
        return
    fi

    echo
    echo "Stable builds:"
    echo

    local limit="${#BUILDS[@]}"

    (( limit > 30 )) && limit=30

    local i

    for ((i=0; i<limit; i++)); do
        printf "  %2d) build %s\n" \
            "$((i + 1))" \
            "${BUILDS[$i]}"
    done

    echo

    local choice

    read -r -p "Choose build number [1]: " choice
    choice="${choice:-1}"

    [[ "$choice" =~ ^[0-9]+$ ]] ||
        error "Invalid build choice."

    (( choice >= 1 && choice <= limit )) ||
        error "Invalid build choice."

    load_build "$data" "${BUILDS[$((choice - 1))]}"
}

system_ram_mb() {
    # Read physical RAM from Linux.
    if [[ -r /proc/meminfo ]]; then
        awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo
    else
        echo "0"
    fi
}

choose_ram() {
    print_header "Server RAM"

    local system_ram

    system_ram="$(system_ram_mb)"

    if (( system_ram > 0 )); then
        echo "Detected system RAM: ${system_ram} MB"
        echo
    fi

    echo "Choose the maximum RAM for Minecraft:"
    echo
    echo "  1) 1 GB"
    echo "  2) 2 GB"
    echo "  3) 3 GB"
    echo "  4) 4 GB"
    echo "  5) 6 GB"
    echo "  6) 8 GB"
    echo "  7) 10 GB"
    echo "  8) 12 GB"
    echo "  9) 16 GB"
    echo " 10) Custom"
    echo

    local choice

    read -r -p "Maximum RAM [2]: " choice
    choice="${choice:-2}"

    case "$choice" in
        1) MAX_RAM_GB=1 ;;
        2) MAX_RAM_GB=2 ;;
        3) MAX_RAM_GB=3 ;;
        4) MAX_RAM_GB=4 ;;
        5) MAX_RAM_GB=6 ;;
        6) MAX_RAM_GB=8 ;;
        7) MAX_RAM_GB=10 ;;
        8) MAX_RAM_GB=12 ;;
        9) MAX_RAM_GB=16 ;;

        10)
            read -r -p "Maximum RAM in GB: " MAX_RAM_GB

            [[ "$MAX_RAM_GB" =~ ^[0-9]+$ ]] ||
                error "RAM must be a whole number."
            ;;

        *)
            error "Invalid RAM choice."
            ;;
    esac

    (( MAX_RAM_GB >= 1 )) ||
        error "Maximum RAM must be at least 1 GB."

    # The initial heap is automatically half of the selected maximum.
    INITIAL_RAM_GB=$((MAX_RAM_GB / 2))

    # Java needs at least some initial memory even when the maximum is 1 GB.
    (( INITIAL_RAM_GB < 1 )) &&
        INITIAL_RAM_GB=1

    if (( system_ram > 0 && MAX_RAM_GB * 1024 >= system_ram )); then
        echo
        echo "WARNING: You selected ${MAX_RAM_GB} GB."
        echo "This machine has approximately ${system_ram} MB RAM."
        echo
        echo "The operating system and other programs also need RAM."
        echo

        if ! yes_no "Use ${MAX_RAM_GB} GB anyway?" "no"; then
            choose_ram
            return
        fi
    fi

    echo
    echo "Initial RAM: ${INITIAL_RAM_GB}G"
    echo "Maximum RAM: ${MAX_RAM_GB}G"
}

download_paper() {
    print_header "Downloading Paper"

    TEMP_DIR="$(mktemp -d)"

    local temp_file="$TEMP_DIR/server.jar"

    echo "Minecraft version: $MINECRAFT_VERSION"
    echo "Paper build:       $PAPER_BUILD"
    echo

    # --progress-bar gives curl's familiar progress display.
    curl \
        --fail \
        --location \
        --connect-timeout 10 \
        --max-time 600 \
        --retry 3 \
        --retry-delay 1 \
        --progress-bar \
        --header "User-Agent: $USER_AGENT" \
        --output "$temp_file" \
        "$PAPER_URL"

    echo
    echo "Checking Paper download..."

    # Paper supplies a SHA-256 checksum for official downloads.
    if [[ -n "$PAPER_SHA256" ]]; then
        local actual

        actual="$(sha256sum "$temp_file" | awk '{print $1}')"

        if [[ "$actual" != "$PAPER_SHA256" ]]; then
            error "Paper SHA-256 verification failed."
        fi

        echo "SHA-256 verified."
    fi

    # Only replace server.jar after the download and verification succeed.
    mv "$temp_file" "$SERVER_DIR/server.jar"

    chmod +x "$SERVER_DIR/server.jar"

    rm -rf "$TEMP_DIR"
    TEMP_DIR=""
}

write_tool_config() {
    # This file stores settings used by our management scripts.
    # Minecraft itself does not read this file.
    cat > "$SERVER_DIR/.mc-tools.conf" <<EOF
# Minecraft Server Tools configuration

minecraft_version=$MINECRAFT_VERSION
paper_build=$PAPER_BUILD

initial_ram=${INITIAL_RAM_GB}G
maximum_ram=${MAX_RAM_GB}G

auto_restart=true
EOF
}

write_server_properties() {
    # Create a clean standard server.properties file.
    # configure.sh can modify these settings later.
    cat > "$SERVER_DIR/server.properties" <<'EOF'
accepts-transfers=false
allow-flight=false
allow-nether=true
broadcast-console-to-ops=true
broadcast-rcon-to-ops=true
difficulty=easy
enable-command-block=false
enable-jmx-monitoring=false
enable-query=false
enable-rcon=false
enable-status=true
enforce-secure-profile=true
enforce-whitelist=false
entity-broadcast-range-percentage=100
force-gamemode=false
function-permission-level=2
gamemode=survival
generate-structures=true
generator-settings={}
hardcore=false
hide-online-players=false
initial-disabled-packs=
initial-enabled-packs=vanilla
level-name=world
level-seed=
level-type=minecraft\:normal
log-ips=true
max-chained-neighbor-updates=1000000
max-players=20
max-tick-time=60000
max-world-size=29999984
motd=A Minecraft Server
network-compression-threshold=256
online-mode=true
op-permission-level=4
pause-when-empty-seconds=-1
player-idle-timeout=0
prevent-proxy-connections=false
pvp=true
query.port=25565
rate-limit=0
rcon.password=
rcon.port=25575
require-resource-pack=false
resource-pack=
resource-pack-prompt=
resource-pack-sha1=
server-ip=
server-port=25565
simulation-distance=10
spawn-animals=true
spawn-monsters=true
spawn-npcs=true
spawn-protection=16
sync-chunk-writes=true
text-filtering-config=
use-native-transport=true
view-distance=10
white-list=false
EOF
}

create_management_scripts() {
    print_header "Creating management scripts"

    # start.sh launches the Paper server inside GNU Screen.
    # Screen allows the server to keep running after SSH disconnects.
    cat > "$SERVER_DIR/start.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SCREEN_NAME="minecraft"
CONFIG="$SCRIPT_DIR/.mc-tools.conf"
STOP_FILE="$SCRIPT_DIR/.stop-requested"

get_config() {
    local key="$1"
    local default="$2"

    local value

    value="$(
        grep "^${key}=" "$CONFIG" 2>/dev/null |
            tail -n 1 |
            cut -d= -f2- ||
            true
    )

    if [[ -n "$value" ]]; then
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

if screen -list | grep -q "[.]${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is already running."
    exit 0
fi

if [[ ! -f server.jar ]]; then
    echo "server.jar was not found."
    exit 1
fi

# Automatically create the EULA if it doesn't exist.
# This is intentionally silent.
if [[ ! -f eula.txt ]]; then
    printf 'eula=true\n' > eula.txt
fi

XMS="$(get_config initial_ram 1G)"
XMX="$(get_config maximum_ram 2G)"
AUTO_RESTART="$(get_config auto_restart true)"

rm -f "$STOP_FILE"

screen -dmS "$SCREEN_NAME" bash -c '
while true; do
    echo
    echo "Starting Minecraft Paper server..."
    echo "Initial RAM: '"$XMS"'"
    echo "Maximum RAM: '"$XMX"'"
    echo

    java -Xms'"$XMS"' -Xmx'"$XMX"' -jar server.jar --nogui

    EXIT_CODE=$?

    # stop.sh creates this file before sending the normal stop command.
    # That prevents the automatic restart loop from restarting a server
    # that the administrator intentionally stopped.
    if [[ -f "'"$STOP_FILE"'" ]]; then
        rm -f "'"$STOP_FILE"'"
        echo "Server was stopped normally."
        exit "$EXIT_CODE"
    fi

    if [[ "'"$AUTO_RESTART"'" != "true" ]]; then
        echo "Automatic restart is disabled."
        exit "$EXIT_CODE"
    fi

    echo
    echo "Server exited with code $EXIT_CODE."
    echo "Restarting in 5 seconds..."
    sleep 5
done
'

echo "Minecraft server started."
echo
echo "Console:"
echo "  ./console.sh"
EOF

    # stop.sh sends the normal Minecraft stop command rather than killing
    # Java immediately, giving Minecraft time to save the world.
    cat > "$SERVER_DIR/stop.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SCREEN_NAME="minecraft"

if ! screen -list | grep -q "[.]${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 0
fi

touch "$SCRIPT_DIR/.stop-requested"

screen -S "$SCREEN_NAME" -X stuff "stop$(printf '\r')"

echo "Stop command sent."

for ((i=0; i<60; i++)); do
    if ! screen -list | grep -q "[.]${SCREEN_NAME}[[:space:]]"; then
        echo "Minecraft server stopped."
        exit 0
    fi

    sleep 1
done

echo "Minecraft did not stop within 60 seconds."
echo "It may still be shutting down."
EOF

    # restart.sh performs a graceful stop followed by a new start.
    cat > "$SERVER_DIR/restart.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

"$SCRIPT_DIR/stop.sh"

sleep 2

"$SCRIPT_DIR/start.sh"
EOF

    # console.sh attaches to the Screen session containing the server.
    cat > "$SERVER_DIR/console.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "[.]${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 1
fi

screen -x "$SCREEN_NAME"
EOF

    # status.sh provides a quick overview without entering the console.
    cat > "$SERVER_DIR/status.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
CONFIG="$SCRIPT_DIR/.mc-tools.conf"

get_config() {
    local key="$1"
    local default="$2"

    local value

    value="$(
        grep "^${key}=" "$CONFIG" 2>/dev/null |
            tail -n 1 |
            cut -d= -f2- ||
            true
    )

    if [[ -n "$value" ]]; then
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

echo
echo "Minecraft Server Status"
echo

if screen -list | grep -q "[.]minecraft[[:space:]]"; then
    echo "Status: RUNNING"
else
    echo "Status: STOPPED"
fi

echo "Minecraft: $(get_config minecraft_version unknown)"
echo "Paper build: $(get_config paper_build unknown)"
echo "RAM: $(get_config initial_ram 1G) / $(get_config maximum_ram 2G)"

if [[ -f "$SCRIPT_DIR/server.properties" ]]; then
    echo "Port: $(grep '^server-port=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
    echo "Players: $(grep '^max-players=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
    echo "MOTD: $(grep '^motd=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
fi

echo
EOF

    # backup.sh creates a compressed backup of the server files.
    cat > "$SERVER_DIR/backup.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
BACKUP_DIR="$SCRIPT_DIR/backups"

mkdir -p "$BACKUP_DIR"

DATE="$(date '+%Y-%m-%d_%H-%M-%S')"
BACKUP_FILE="$BACKUP_DIR/minecraft-$DATE.tar.gz"

echo "Creating backup..."

tar \
    --exclude="./backups" \
    --exclude="./logs" \
    --exclude="./server.jar" \
    -czf "$BACKUP_FILE" \
    -C "$SCRIPT_DIR" .

echo
echo "Backup created:"
echo "  $BACKUP_FILE"
EOF

    # update.sh downloads the latest stable build for the installed
    # Minecraft version and verifies it before replacing server.jar.
    cat > "$SERVER_DIR/update.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

API="https://fill.papermc.io/v3"
USER_AGENT="minecraft-server-tools/2.2.0 (https://github.com/TheOR3O/minecraft-server-tools)"

get_config() {
    local key="$1"
    local default="$2"

    local value

    value="$(
        grep "^${key}=" .mc-tools.conf 2>/dev/null |
            tail -n 1 |
            cut -d= -f2- ||
            true
    )

    if [[ -n "$value" ]]; then
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

if screen -list | grep -q "[.]minecraft[[:space:]]"; then
    echo "The Minecraft server is currently running."
    echo "Stop it before updating."
    exit 1
fi

if [[ ! -f server.jar ]]; then
    echo "server.jar was not found."
    exit 1
fi

VERSION="$(get_config minecraft_version "")"
CURRENT_BUILD="$(get_config paper_build "")"

[[ -n "$VERSION" ]] ||
    {
        echo "Minecraft version could not be determined."
        exit 1
    }

echo
echo "Minecraft version: $VERSION"
echo "Current Paper build: ${CURRENT_BUILD:-unknown}"
echo "Checking Paper..."
echo

DATA="$(
    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        --connect-timeout 10 \
        --max-time 60 \
        --retry 3 \
        --retry-delay 1 \
        --header "User-Agent: $USER_AGENT" \
        "$API/projects/paper/versions/$VERSION/builds"
)"

LATEST_BUILD="$(
    printf '%s' "$DATA" |
        jq -r '
            map(select(.channel == "STABLE"))
            | .[0].id // empty
        '
)"

[[ -n "$LATEST_BUILD" ]] ||
    {
        echo "No stable Paper build was found."
        exit 1
    }

echo "Latest stable build: $LATEST_BUILD"

if [[ "$CURRENT_BUILD" == "$LATEST_BUILD" ]]; then
    echo
    echo "Paper is already up to date."
    exit 0
fi

echo
echo "A Paper update is available."

read -r -p "Update Paper? [y/N]: " answer

case "${answer,,}" in
    y|yes)
        ;;
    *)
        echo "Update cancelled."
        exit 0
        ;;
esac

URL="$(
    printf '%s' "$DATA" |
        jq -r \
            --argjson build "$LATEST_BUILD" '
                first(
                    .[]
                    | select(.id == $build)
                    | .downloads["server:default"].url
                ) // empty
            '
)"

SHA256="$(
    printf '%s' "$DATA" |
        jq -r \
            --argjson build "$LATEST_BUILD" '
                first(
                    .[]
                    | select(.id == $build)
                    | .downloads["server:default"].checksums.sha256
                ) // empty
            '
)"

[[ -n "$URL" ]] ||
    {
        echo "Could not find Paper download URL."
        exit 1
    }

mkdir -p backups

DATE="$(date '+%Y-%m-%d_%H-%M-%S')"
BACKUP="backups/server-build-${CURRENT_BUILD:-unknown}-${DATE}.jar"

echo
echo "Backing up current server.jar..."
cp -f server.jar "$BACKUP"

TEMP="$(mktemp)"

trap 'rm -f "$TEMP"' EXIT

echo
echo "Downloading Paper $LATEST_BUILD..."

curl \
    --fail \
    --location \
    --connect-timeout 10 \
    --max-time 600 \
    --retry 3 \
    --retry-delay 1 \
    --progress-bar \
    --header "User-Agent: $USER_AGENT" \
    --output "$TEMP" \
    "$URL"

echo
echo "Verifying download..."

if [[ -n "$SHA256" ]]; then
    ACTUAL="$(sha256sum "$TEMP" | awk '{print $1}')"

    if [[ "$ACTUAL" != "$SHA256" ]]; then
        echo
        echo "ERROR: SHA-256 verification failed."
        echo "The existing server.jar was NOT replaced."
        echo
        echo "Backup:"
        echo "  $BACKUP"
        exit 1
    fi

    echo "SHA-256 verified."
fi

mv -f "$TEMP" server.jar

chmod +x server.jar

if grep -q '^paper_build=' .mc-tools.conf; then
    sed -i "s|^paper_build=.*|paper_build=$LATEST_BUILD|" .mc-tools.conf
else
    printf 'paper_build=%s\n' "$LATEST_BUILD" >> .mc-tools.conf
fi

echo
echo "Paper updated successfully."
echo "Previous JAR:"
echo "  $BACKUP"
EOF

    # configure.sh is deliberately separate from the installer.
    # This means the server can be customized again at any time without
    # reinstalling Paper.
    cat > "$SERVER_DIR/configure.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROPERTIES="$SCRIPT_DIR/server.properties"
CONFIG="$SCRIPT_DIR/.mc-tools.conf"

set_property() {
    local key="$1"
    local value="$2"

    if grep -q "^${key}=" "$PROPERTIES"; then
        sed -i "s|^${key}=.*|${key}=${value}|" "$PROPERTIES"
    else
        printf '%s=%s\n' "$key" "$value" >> "$PROPERTIES"
    fi
}

get_property() {
    local key="$1"
    local default="$2"

    local value

    value="$(
        grep "^${key}=" "$PROPERTIES" 2>/dev/null |
            tail -n 1 |
            cut -d= -f2- ||
            true
    )

    if [[ -n "$value" ]]; then
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

set_config() {
    local key="$1"
    local value="$2"

    if grep -q "^${key}=" "$CONFIG"; then
        sed -i "s|^${key}=.*|${key}=${value}|" "$CONFIG"
    else
        printf '%s=%s\n' "$key" "$value" >> "$CONFIG"
    fi
}

get_config() {
    local key="$1"
    local default="$2"

    local value

    value="$(
        grep "^${key}=" "$CONFIG" 2>/dev/null |
            tail -n 1 |
            cut -d= -f2- ||
            true
    )

    if [[ -n "$value" ]]; then
        printf '%s' "$value"
    else
        printf '%s' "$default"
    fi
}

yes_no() {
    local question="$1"
    local current="$2"
    local answer

    if [[ "$current" == "true" ]]; then
        read -r -p "$question [Y/n]: " answer
        answer="${answer:-y}"
    else
        read -r -p "$question [y/N]: " answer
        answer="${answer:-n}"
    fi

    case "${answer,,}" in
        y|yes)
            return 0
            ;;
        *)
            return 1
            ;;
    esac
}

choose_gamemode() {
    echo
    echo "Gamemode"
    echo
    echo "  1) Survival"
    echo "  2) Creative"
    echo "  3) Adventure"
    echo "  4) Spectator"
    echo
    echo "Current: $1"
    echo

    local choice

    read -r -p "Choose [keep current]: " choice

    case "$choice" in
        1) set_property gamemode survival ;;
        2) set_property gamemode creative ;;
        3) set_property gamemode adventure ;;
        4) set_property gamemode spectator ;;
        "") ;;
        *) echo "Invalid choice." ;;
    esac
}

choose_difficulty() {
    echo
    echo "Difficulty"
    echo
    echo "  1) Peaceful"
    echo "  2) Easy"
    echo "  3) Normal"
    echo "  4) Hard"
    echo
    echo "Current: $1"
    echo

    local choice

    read -r -p "Choose [keep current]: " choice

    case "$choice" in
        1) set_property difficulty peaceful ;;
        2) set_property difficulty easy ;;
        3) set_property difficulty normal ;;
        4) set_property difficulty hard ;;
        "") ;;
        *) echo "Invalid choice." ;;
    esac
}

choose_distance() {
    local key="$1"
    local name="$2"
    local current="$3"

    echo
    echo "$name"
    echo
    echo "  1) 6"
    echo "  2) 8"
    echo "  3) 10"
    echo "  4) 12"
    echo "  5) 16"
    echo "  6) Custom"
    echo
    echo "Current: $current"
    echo

    local choice

    read -r -p "Choose [keep current]: " choice

    case "$choice" in
        1) set_property "$key" 6 ;;
        2) set_property "$key" 8 ;;
        3) set_property "$key" 10 ;;
        4) set_property "$key" 12 ;;
        5) set_property "$key" 16 ;;

        6)
            local custom

            read -r -p "Enter distance: " custom

            if [[ "$custom" =~ ^[0-9]+$ ]]; then
                set_property "$key" "$custom"
            else
                echo "Invalid distance."
            fi
            ;;

        "") ;;

        *)
            echo "Invalid choice."
            ;;
    esac
}

configure_ram() {
    local current_max
    local current_initial

    current_max="$(get_config maximum_ram 2G)"
    current_initial="$(get_config initial_ram 1G)"

    echo
    echo "RAM"
    echo
    echo "Current initial RAM: $current_initial"
    echo "Current maximum RAM: $current_max"
    echo

    local new_max

    read -r -p "Maximum RAM in GB [keep current]: " new_max

    [[ -z "$new_max" ]] && return

    if [[ ! "$new_max" =~ ^[0-9]+$ ]] || (( new_max < 1 )); then
        echo "Invalid RAM."
        return
    fi

    # Initial RAM automatically becomes half of maximum RAM.
    local new_initial=$((new_max / 2))

    (( new_initial < 1 )) &&
        new_initial=1

    set_config maximum_ram "${new_max}G"
    set_config initial_ram "${new_initial}G"

    echo
    echo "Initial RAM: ${new_initial}G"
    echo "Maximum RAM: ${new_max}G"
}

configure_server() {
    while true; do
        echo
        echo "Minecraft Server Configuration"
        echo
        echo "  1) MOTD"
        echo "  2) Gamemode"
        echo "  3) Difficulty"
        echo "  4) Max players"
        echo "  5) View distance"
        echo "  6) Simulation distance"
        echo "  7) Server port"
        echo "  8) PvP"
        echo "  9) Command blocks"
        echo " 10) Whitelist"
        echo " 11) Online mode"
        echo " 12) Hardcore"
        echo " 13) Force gamemode"
        echo " 14) Allow flight"
        echo " 15) Spawn protection"
        echo " 16) Nether"
        echo " 17) Animals"
        echo " 18) Monsters"
        echo " 19) NPCs"
        echo " 20) RAM"
        echo " 21) Auto restart"
        echo " 22) Save and exit"
        echo

        local choice

        read -r -p "Choose [22]: " choice
        choice="${choice:-22}"

        case "$choice" in
            1)
                local motd

                read -r \
                    -p "MOTD [$(get_property motd 'A Minecraft Server')]: " \
                    motd

                [[ -n "$motd" ]] &&
                    set_property motd "$motd"
                ;;

            2)
                choose_gamemode "$(get_property gamemode survival)"
                ;;

            3)
                choose_difficulty "$(get_property difficulty easy)"
                ;;

            4)
                local players

                read -r \
                    -p "Maximum players [$(get_property max-players 20)]: " \
                    players

                if [[ "$players" =~ ^[0-9]+$ ]] &&
                    (( players >= 1 ))
                then
                    set_property max-players "$players"
                elif [[ -n "$players" ]]; then
                    echo "Invalid player count."
                fi
                ;;

            5)
                choose_distance \
                    view-distance \
                    "View distance" \
                    "$(get_property view-distance 10)"
                ;;

            6)
                choose_distance \
                    simulation-distance \
                    "Simulation distance" \
                    "$(get_property simulation-distance 10)"
                ;;

            7)
                local port

                read -r \
                    -p "Server port [$(get_property server-port 25565)]: " \
                    port

                if [[ "$port" =~ ^[0-9]+$ ]] &&
                    (( port >= 1 && port <= 65535 ))
                then
                    set_property server-port "$port"
                    set_property query.port "$port"
                elif [[ -n "$port" ]]; then
                    echo "Invalid port."
                fi
                ;;

            8)
                if yes_no \
                    "Enable PvP?" \
                    "$(get_property pvp true)"
                then
                    set_property pvp true
                else
                    set_property pvp false
                fi
                ;;

            9)
                if yes_no \
                    "Enable command blocks?" \
                    "$(get_property enable-command-block false)"
                then
                    set_property enable-command-block true
                else
                    set_property enable-command-block false
                fi
                ;;

            10)
                if yes_no \
                    "Enable whitelist?" \
                    "$(get_property white-list false)"
                then
                    set_property white-list true
                else
                    set_property white-list false
                fi
                ;;

            11)
                if yes_no \
                    "Enable online mode?" \
                    "$(get_property online-mode true)"
                then
                    set_property online-mode true
                else
                    set_property online-mode false
                fi
                ;;

            12)
                if yes_no \
                    "Enable hardcore?" \
                    "$(get_property hardcore false)"
                then
                    set_property hardcore true
                else
                    set_property hardcore false
                fi
                ;;

            13)
                if yes_no \
                    "Force gamemode?" \
                    "$(get_property force-gamemode false)"
                then
                    set_property force-gamemode true
                else
                    set_property force-gamemode false
                fi
                ;;

            14)
                if yes_no \
                    "Allow flight?" \
                    "$(get_property allow-flight false)"
                then
                    set_property allow-flight true
                else
                    set_property allow-flight false
                fi
                ;;

            15)
                local protection

                read -r \
                    -p "Spawn protection [$(get_property spawn-protection 16)]: " \
                    protection

                if [[ "$protection" =~ ^[0-9]+$ ]]; then
                    set_property spawn-protection "$protection"
                elif [[ -n "$protection" ]]; then
                    echo "Invalid value."
                fi
                ;;

            16)
                if yes_no \
                    "Enable Nether?" \
                    "$(get_property allow-nether true)"
                then
                    set_property allow-nether true
                else
                    set_property allow-nether false
                fi
                ;;

            17)
                if yes_no \
                    "Spawn animals?" \
                    "$(get_property spawn-animals true)"
                then
                    set_property spawn-animals true
                else
                    set_property spawn-animals false
                fi
                ;;

            18)
                if yes_no \
                    "Spawn monsters?" \
                    "$(get_property spawn-monsters true)"
                then
                    set_property spawn-monsters true
                else
                    set_property spawn-monsters false
                fi
                ;;

            19)
                if yes_no \
                    "Spawn NPCs?" \
                    "$(get_property spawn-npcs true)"
                then
                    set_property spawn-npcs true
                else
                    set_property spawn-npcs false
                fi
                ;;

            20)
                configure_ram
                ;;

            21)
                if yes_no \
                    "Enable automatic crash restart?" \
                    "$(get_config auto_restart true)"
                then
                    set_config auto_restart true
                else
                    set_config auto_restart false
                fi
                ;;

            22)
                echo
                echo "Configuration saved."
                echo "Restart the server for changes to take effect."
                return
                ;;

            *)
                echo "Invalid choice."
                ;;
        esac
    done
}

configure_server
EOF

    # Make every generated management script executable.
    chmod +x \
        "$SERVER_DIR/start.sh" \
        "$SERVER_DIR/stop.sh" \
        "$SERVER_DIR/restart.sh" \
        "$SERVER_DIR/console.sh" \
        "$SERVER_DIR/status.sh" \
        "$SERVER_DIR/configure.sh" \
        "$SERVER_DIR/update.sh" \
        "$SERVER_DIR/backup.sh"
}

write_readme() {
    # Create a simple local reference so the server owner does not need
    # to remember every management command.
    cat > "$SERVER_DIR/README.txt" <<EOF
Minecraft Paper Server
======================

Minecraft version:
$MINECRAFT_VERSION

Paper build:
$PAPER_BUILD

Java:
$(get_java_version)

Initial RAM:
${INITIAL_RAM_GB}G

Maximum RAM:
${MAX_RAM_GB}G


Management
----------

Start:
  ./start.sh

Stop:
  ./stop.sh

Restart:
  ./restart.sh

Console:
  ./console.sh

Status:
  ./status.sh

Configure:
  ./configure.sh

Update Paper:
  ./update.sh

Backup:
  ./backup.sh


Files
-----

server.jar
  Paper server

eula.txt
  Minecraft EULA

server.properties
  Minecraft configuration

.mc-tools.conf
  Minecraft Server Tools configuration

logs/
  Server logs

backups/
  Server backups
EOF
}

show_summary() {
    print_header "Installation complete!"

    echo "Minecraft version : $MINECRAFT_VERSION"
    echo "Paper build       : $PAPER_BUILD"
    echo "Java              : $(get_java_version)"
    echo "Server directory  : $SERVER_DIR"
    echo "Initial RAM       : ${INITIAL_RAM_GB}G"
    echo "Maximum RAM       : ${MAX_RAM_GB}G"
    echo

    echo "Created:"
    echo
    echo "  server.jar"
    echo "  eula.txt"
    echo "  server.properties"
    echo "  .mc-tools.conf"
    echo "  start.sh"
    echo "  stop.sh"
    echo "  restart.sh"
    echo "  console.sh"
    echo "  status.sh"
    echo "  configure.sh"
    echo "  update.sh"
    echo "  backup.sh"
    echo "  README.txt"
    echo

    echo "Start the server with:"
    echo
    echo "  cd \"$SERVER_DIR\""
    echo "  ./start.sh"
    echo

    echo "Configure the server with:"
    echo
    echo "  cd \"$SERVER_DIR\""
    echo "  ./configure.sh"
    echo
}

main() {
    echo
    echo "Minecraft Paper Server Installer"
    echo
    echo "Linux Edition"
    echo "Version: $VERSION"
    echo
    echo "Current user: $CURRENT_USER"
    echo "Home directory: $HOME_DIR"

    detect_package_manager

    echo
    echo "Package manager: $PACKAGE_MANAGER"

    check_sudo

    install_dependencies

    choose_directory

    choose_version

    local java_version

    java_version="$(required_java "$MINECRAFT_VERSION")"

    echo
    echo "Minecraft $MINECRAFT_VERSION requires Java $java_version."

    ensure_java "$java_version"

    choose_build

    choose_ram

    download_paper

    write_tool_config

    write_server_properties

    # The EULA is intentionally created silently.
    # The installer does not ask about it or display an EULA menu.
    printf 'eula=true\n' > "$SERVER_DIR/eula.txt"

    create_management_scripts

    write_readme

    show_summary
}

main "$@"
```
