```bash
#!/usr/bin/env bash

set -Eeuo pipefail

VERSION="2.0.0"
PROJECT_NAME="minecraft-server-tools"
PROJECT_URL="https://github.com/TheOR3O/minecraft-server-tools"

PAPER_API="https://fill.papermc.io/v3"
USER_AGENT="${PROJECT_NAME}/${VERSION} (${PROJECT_URL})"

CURRENT_USER="$(id -un)"
HOME_DIR="${HOME:-$(getent passwd "$CURRENT_USER" | cut -d: -f6)}"

SERVER_DIR=""
MINECRAFT_VERSION=""
PAPER_BUILD=""
PAPER_URL=""
PAPER_SHA256=""

MAX_RAM=""
INITIAL_RAM=""

PACKAGE_MANAGER=""
APT_UPDATED=false

TEMP_DIR=""

cleanup() {
    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf "$TEMP_DIR"
    fi
}

trap cleanup EXIT

error() {
    echo
    echo "ERROR: $*" >&2
    exit 1
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

pause() {
    echo
    read -r -p "Press Enter to continue..." _ </dev/tty
}

ask() {
    local variable="$1"
    local prompt="$2"

    read -r -p "$prompt" "$variable" </dev/tty
}

yes_no() {
    local question="$1"
    local default="$2"
    local answer

    while true; do
        if [[ "$default" == "yes" ]]; then
            read -r -p "$question [Y/n]: " answer </dev/tty
            answer="${answer:-y}"
        else
            read -r -p "$question [y/N]: " answer </dev/tty
            answer="${answer:-n}"
        fi

        case "${answer,,}" in
            y|yes)
                return 0
                ;;
            n|no)
                return 1
                ;;
            *)
                echo "Please enter Y or N."
                ;;
        esac
    done
}

header() {
    echo
    echo "$1"
    echo
}

detect_package_manager() {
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
        error "No supported package manager was detected."
    fi
}

apt_update_once() {
    if [[ "$APT_UPDATED" == true ]]; then
        return
    fi

    echo "Updating package lists..."
    sudo apt-get update

    APT_UPDATED=true
}

install_packages() {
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

check_sudo() {
    if ! command_exists sudo; then
        error "sudo is required. Install sudo or run this installer as a user with sudo available."
    fi

    sudo -v || error "Could not obtain sudo permission."
}

install_dependencies() {
    local missing=()

    command_exists curl || missing+=("curl")
    command_exists jq || missing+=("jq")
    command_exists screen || missing+=("screen")
    command_exists sha256sum || missing+=("coreutils")

    if [[ "${#missing[@]}" -eq 0 ]]; then
        return
    fi

    header "Installing required tools"

    echo "Missing:"
    printf '  %s\n' "${missing[@]}"

    install_packages "${missing[@]}"
}

get_java_major() {
    if ! command_exists java; then
        echo 0
        return
    fi

    local version

    version="$(java -version 2>&1 || true)"

    if [[ "$version" =~ version[[:space:]]\"([0-9]+) ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi

    echo 0
}

get_java_version() {
    if ! command_exists java; then
        echo "Not installed"
        return
    fi

    java -version 2>&1 |
        sed -n '1s/.*version "\([^"]*\)".*/\1/p'
}

apt_java_package_installed() {
    local package="$1"

    dpkg-query -W -f='${Status}' "$package" 2>/dev/null |
        grep -q "install ok installed"
}

find_installed_java_package() {
    local major="$1"

    JAVA_PACKAGE=""

    if [[ "$PACKAGE_MANAGER" != "apt" ]]; then
        return
    fi

    local packages=()

    case "$major" in
        8)
            packages=(
                openjdk-8-jre
                openjdk-8-jdk
            )
            ;;

        11)
            packages=(
                openjdk-11-jre
                openjdk-11-jdk
            )
            ;;

        17)
            packages=(
                openjdk-17-jre
                openjdk-17-jdk
            )
            ;;

        21)
            packages=(
                openjdk-21-jre
                openjdk-21-jdk
            )
            ;;

        25)
            packages=(
                openjdk-25-jre
                openjdk-25-jdk
                java-25-amazon-corretto
                java-25-amazon-corretto-jdk
            )
            ;;
    esac

    local package

    for package in "${packages[@]}"; do
        if apt_java_package_installed "$package"; then
            JAVA_PACKAGE="$package"
            return
        fi
    done
}

update_existing_java() {
    local major="$1"

    if [[ "$PACKAGE_MANAGER" != "apt" ]]; then
        return 1
    fi

    find_installed_java_package "$major"

    if [[ -z "$JAVA_PACKAGE" ]]; then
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
        "$JAVA_PACKAGE"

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
}

install_java_debian() {
    local major="$1"

    case "$major" in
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

        17)
            apt_update_once
            sudo DEBIAN_FRONTEND=noninteractive \
                apt-get install -y openjdk-17-jre
            ;;

        11)
            apt_update_once
            sudo DEBIAN_FRONTEND=noninteractive \
                apt-get install -y openjdk-11-jre
            ;;

        8)
            apt_update_once
            sudo DEBIAN_FRONTEND=noninteractive \
                apt-get install -y openjdk-8-jre
            ;;

        *)
            error "Java $major cannot be installed automatically on this system."
            ;;
    esac
}

install_corretto_25() {
    header "Installing Java 25"

    echo "Installing Amazon Corretto 25..."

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

    sudo apt-get update

    sudo DEBIAN_FRONTEND=noninteractive \
        apt-get install \
        -y \
        java-25-amazon-corretto-jdk
}

install_java_other() {
    local major="$1"

    case "$PACKAGE_MANAGER" in
        dnf)
            case "$major" in
                21) sudo dnf install -y java-21-openjdk ;;
                25) sudo dnf install -y java-25-openjdk ;;
                17) sudo dnf install -y java-17-openjdk ;;
                *) error "Java $major is not supported automatically on this distribution." ;;
            esac
            ;;

        yum)
            case "$major" in
                21) sudo yum install -y java-21-openjdk ;;
                25) sudo yum install -y java-25-openjdk ;;
                17) sudo yum install -y java-17-openjdk ;;
                *) error "Java $major is not supported automatically on this distribution." ;;
            esac
            ;;

        pacman)
            case "$major" in
                21) sudo pacman -S --noconfirm jre21-openjdk ;;
                25) sudo pacman -S --noconfirm jre-openjdk ;;
                17) sudo pacman -S --noconfirm jre17-openjdk ;;
                *) error "Java $major is not supported automatically on this distribution." ;;
            esac
            ;;

        zypper)
            case "$major" in
                21) sudo zypper --non-interactive install java-21-openjdk ;;
                25) sudo zypper --non-interactive install java-25-openjdk ;;
                17) sudo zypper --non-interactive install java-17-openjdk ;;
                *) error "Java $major is not supported automatically on this distribution." ;;
            esac
            ;;

        *)
            error "Unsupported package manager."
            ;;
    esac
}

ensure_java() {
    local required="$1"
    local installed

    installed="$(get_java_major)"

    echo
    echo "Required Java: $required"

    if (( installed == required )); then
        if ! update_existing_java "$required"; then
            echo "Java $required detected: $(get_java_version)"
            echo "Automatic package update is not available for this package manager."
        fi

        return
    fi

    if (( installed > 0 )); then
        echo "Java $installed detected."
        echo "Java $required is required for this Paper version."
        echo
    else
        echo "Java is not installed."
    fi

    if [[ "$PACKAGE_MANAGER" == "apt" ]]; then
        install_java_debian "$required"
    else
        install_java_other "$required"
    fi

    installed="$(get_java_major)"

    if (( installed != required )); then
        error "Java $required could not be configured correctly. Detected Java $installed."
    fi

    echo
    echo "Java configured successfully:"
    echo "  $(get_java_version)"
}

required_java() {
    local version="$1"

    if [[ "$version" =~ ^26\. ]]; then
        echo 25
    elif [[ "$version" =~ ^1\.20|^1\.21 ]]; then
        echo 21
    elif [[ "$version" =~ ^1\.17|^1\.18|^1\.19 ]]; then
        echo 17
    elif [[ "$version" == "1.16.5" ]]; then
        echo 16
    elif [[ "$version" =~ ^1\.12|^1\.13|^1\.14|^1\.15 ]]; then
        echo 11
    else
        echo 8
    fi
}

choose_directory() {
    header "Server location"

    echo "  1) ~/minecraft"
    echo "  2) ~/Minecraft"
    echo "  3) Custom directory"
    echo "  4) Current directory"
    echo

    local choice

    read -r -p "Choose [1]: " choice </dev/tty
    choice="${choice:-1}"

    case "$choice" in
        1)
            SERVER_DIR="$HOME_DIR/minecraft"
            ;;

        2)
            SERVER_DIR="$HOME_DIR/Minecraft"
            ;;

        3)
            ask SERVER_DIR "Enter server directory: "

            [[ -n "$SERVER_DIR" ]] ||
                error "No directory specified."

            if [[ "$SERVER_DIR" == "~/"* ]]; then
                SERVER_DIR="$HOME_DIR/${SERVER_DIR#~/}"
            elif [[ "$SERVER_DIR" == "~" ]]; then
                SERVER_DIR="$HOME_DIR"
            elif [[ "$SERVER_DIR" != /* ]]; then
                SERVER_DIR="$(pwd)/$SERVER_DIR"
            fi
            ;;

        4)
            SERVER_DIR="$(pwd)"
            ;;

        *)
            error "Invalid choice."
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

paper_get() {
    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        --header "User-Agent: $USER_AGENT" \
        "$1"
}

choose_version() {
    header "Paper version"

    echo "Getting available Minecraft versions..."

    local data

    data="$(paper_get "$PAPER_API/projects/paper")" ||
        error "Could not contact Paper's downloads API."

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

    read -r -p "Choose [1]: " choice </dev/tty
    choice="${choice:-1}"

    case "$choice" in
        1)
            MINECRAFT_VERSION="${VERSIONS[0]}"
            ;;

        2)
            echo
            echo "Recent versions:"
            echo

            local limit="${#VERSIONS[@]}"

            (( limit > 30 )) && limit=30

            local i

            for ((i=0; i<limit; i++)); do
                printf "  %2d) %s\n" "$((i+1))" "${VERSIONS[$i]}"
            done

            echo

            local selected

            read -r -p "Choose version number: " selected </dev/tty

            [[ "$selected" =~ ^[0-9]+$ ]] ||
                error "Invalid version."

            (( selected >= 1 && selected <= limit )) ||
                error "Invalid version."

            MINECRAFT_VERSION="${VERSIONS[$((selected-1))]}"
            ;;

        3)
            ask MINECRAFT_VERSION "Minecraft version: "

            [[ -n "$MINECRAFT_VERSION" ]] ||
                error "No Minecraft version entered."
            ;;

        *)
            error "Invalid choice."
            ;;
    esac

    echo
    echo "Minecraft version: $MINECRAFT_VERSION"
}

get_build_info() {
    local data

    data="$(
        paper_get \
            "$PAPER_API/projects/paper/versions/$MINECRAFT_VERSION/builds"
    )" || return 1

    PAPER_BUILD="$(
        printf '%s' "$data" |
            jq -r '
                map(select(.channel == "STABLE"))
                | .[0].id // empty
            '
    )"

    PAPER_URL="$(
        printf '%s' "$data" |
            jq -r '
                first(
                    .[]
                    | select(.channel == "STABLE")
                    | .downloads["server:default"].url
                ) // empty
            '
    )"

    PAPER_SHA256="$(
        printf '%s' "$data" |
            jq -r '
                first(
                    .[]
                    | select(.channel == "STABLE")
                    | .downloads["server:default"].checksums.sha256
                ) // empty
            '
    )"

    [[ -n "$PAPER_BUILD" ]] &&
        [[ -n "$PAPER_URL" ]]
}

choose_build() {
    header "Paper build"

    echo "Finding the latest stable build..."

    get_build_info ||
        error "No stable Paper build was found for Minecraft $MINECRAFT_VERSION."

    echo
    echo "Latest stable build: $PAPER_BUILD"

    if yes_no "Use this build?" yes; then
        return
    fi

    local data

    data="$(
        paper_get \
            "$PAPER_API/projects/paper/versions/$MINECRAFT_VERSION/builds"
    )" || error "Could not retrieve Paper builds."

    mapfile -t BUILDS < <(
        printf '%s' "$data" |
            jq -r '
                map(select(.channel == "STABLE"))
                | .[].id
            '
    )

    echo
    echo "Stable builds:"
    printf '  %s\n' "${BUILDS[@]}"
    echo

    ask PAPER_BUILD "Build number: "

    local found=false
    local build

    for build in "${BUILDS[@]}"; do
        if [[ "$build" == "$PAPER_BUILD" ]]; then
            found=true
            break
        fi
    done

    [[ "$found" == true ]] ||
        error "That stable build does not exist."

    PAPER_URL="$(
        printf '%s' "$data" |
            jq -r \
                --argjson build "$PAPER_BUILD" '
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
                --argjson build "$PAPER_BUILD" '
                    first(
                        .[]
                        | select(.id == $build)
                        | .downloads["server:default"].checksums.sha256
                    ) // empty
                '
    )"
}

system_ram_mb() {
    if [[ -r /proc/meminfo ]]; then
        awk '/MemTotal:/ {print int($2/1024)}' /proc/meminfo
        return
    fi

    echo 0
}

choose_ram() {
    header "Server RAM"

    local system_ram
    system_ram="$(system_ram_mb)"

    if (( system_ram > 0 )); then
        echo "Detected system RAM: ${system_ram} MB"
        echo
    fi

    echo "  1) 1G"
    echo "  2) 2G"
    echo "  3) 3G"
    echo "  4) 4G"
    echo "  5) 6G"
    echo "  6) 8G"
    echo "  7) 10G"
    echo "  8) 12G"
    echo "  9) 16G"
    echo " 10) Custom"
    echo

    local choice

    read -r -p "Maximum RAM [2]: " choice </dev/tty
    choice="${choice:-2}"

    case "$choice" in
        1) MAX_RAM=1 ;;
        2) MAX_RAM=2 ;;
        3) MAX_RAM=3 ;;
        4) MAX_RAM=4 ;;
        5) MAX_RAM=6 ;;
        6) MAX_RAM=8 ;;
        7) MAX_RAM=10 ;;
        8) MAX_RAM=12 ;;
        9) MAX_RAM=16 ;;

        10)
            local custom
            ask custom "Maximum RAM in GB: "

            [[ "$custom" =~ ^[0-9]+$ ]] ||
                error "RAM must be a whole number of GB."

            MAX_RAM="$custom"
            ;;

        *)
            error "Invalid RAM choice."
            ;;
    esac

    if (( MAX_RAM < 1 )); then
        error "Maximum RAM must be at least 1 GB."
    fi

    if (( system_ram > 0 && MAX_RAM * 1024 >= system_ram )); then
        echo
        echo "Warning: You selected ${MAX_RAM}G, but this machine has approximately ${system_ram} MB RAM."
        echo "The server needs some RAM left for Linux and other processes."
        echo

        if ! yes_no "Use ${MAX_RAM}G anyway?" no; then
            choose_ram
            return
        fi
    fi

    INITIAL_RAM=$((MAX_RAM / 2))

    if (( INITIAL_RAM < 1 )); then
        INITIAL_RAM=1
    fi

    MAX_RAM="${MAX_RAM}G"
    INITIAL_RAM="${INITIAL_RAM}G"

    echo
    echo "Initial RAM: $INITIAL_RAM"
    echo "Maximum RAM: $MAX_RAM"
}

download_paper() {
    header "Downloading Paper"

    TEMP_DIR="$(mktemp -d)"

    local temp_file="$TEMP_DIR/server.jar"

    echo "Minecraft: $MINECRAFT_VERSION"
    echo "Paper build: $PAPER_BUILD"
    echo

    curl \
        --fail \
        --location \
        --progress-bar \
        --header "User-Agent: $USER_AGENT" \
        --output "$temp_file" \
        "$PAPER_URL"

    echo
    echo "Verifying download..."

    if [[ -n "$PAPER_SHA256" ]]; then
        local actual

        actual="$(sha256sum "$temp_file" | awk '{print $1}')"

        if [[ "$actual" != "$PAPER_SHA256" ]]; then
            error "Paper SHA-256 verification failed."
        fi

        echo "SHA-256 verified."
    else
        echo "Paper did not provide a checksum."
    fi

    mv "$temp_file" "$SERVER_DIR/server.jar"

    chmod +x "$SERVER_DIR/server.jar"

    rm -rf "$TEMP_DIR"
    TEMP_DIR=""
}

write_initial_eula() {
    printf 'eula=true\n' > "$SERVER_DIR/eula.txt"
}

create_management_scripts() {
    header "Creating management scripts"

    cat > "$SERVER_DIR/start.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

SCREEN_NAME="minecraft"

if screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is already running."
    exit 0
fi

if [[ ! -f server.jar ]]; then
    echo "server.jar was not found."
    exit 1
fi

if [[ ! -f eula.txt ]]; then
    printf 'eula=true\n' > eula.txt
fi

XMS="$(grep '^initial-ram=' server.properties 2>/dev/null | cut -d= -f2- || true)"
XMX="$(grep '^maximum-ram=' server.properties 2>/dev/null | cut -d= -f2- || true)"
AUTO_RESTART="$(grep '^auto-restart=' server.properties 2>/dev/null | cut -d= -f2- || true)"

XMS="${XMS:-1G}"
XMX="${XMX:-2G}"
AUTO_RESTART="${AUTO_RESTART:-true}"

mkdir -p logs

screen -dmS "$SCREEN_NAME" bash -c '
while true; do
    echo "Starting Minecraft Paper server..."
    echo "Xms='"$XMS"'"
    echo "Xmx='"$XMX"'"

    java -Xms'"$XMS"' -Xmx'"$XMX"' -jar server.jar --nogui

    EXIT_CODE=$?

    if [[ "'"$AUTO_RESTART"'" != "true" ]]; then
        exit "$EXIT_CODE"
    fi

    echo
    echo "Minecraft stopped with exit code $EXIT_CODE."
    echo "Restarting in 5 seconds..."
    sleep 5
done
'

echo "Minecraft server started."
echo "Run ./console.sh to open the console."
EOF

    cat > "$SERVER_DIR/stop.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 0
fi

screen -S "$SCREEN_NAME" -X stuff "stop$(printf '\r')"

echo "Stop command sent."

for ((i=0; i<60; i++)); do
    if ! screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
        echo "Minecraft server stopped."
        exit 0
    fi

    sleep 1
done

echo "Minecraft did not stop within 60 seconds."
echo "It may still be shutting down."
EOF

    cat > "$SERVER_DIR/restart.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

"$SCRIPT_DIR/stop.sh"

sleep 2

"$SCRIPT_DIR/start.sh"
EOF

    cat > "$SERVER_DIR/console.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 1
fi

screen -r "$SCREEN_NAME"
EOF

    cat > "$SERVER_DIR/status.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

echo "Minecraft Server Status"
echo

if screen -list | grep -q "\.minecraft[[:space:]]"; then
    echo "Status: RUNNING"
else
    echo "Status: STOPPED"
fi

if command -v java >/dev/null 2>&1; then
    echo "Java: $(java -version 2>&1 | head -n 1)"
fi

if [[ -f "$SCRIPT_DIR/server.properties" ]]; then
    echo "Minecraft: $(grep '^minecraft-version=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
    echo "Paper build: $(grep '^paper-build=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
    echo "RAM: $(grep '^initial-ram=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-) / $(grep '^maximum-ram=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
    echo "Port: $(grep '^server-port=' "$SCRIPT_DIR/server.properties" | cut -d= -f2-)"
fi
EOF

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
    -czf "$BACKUP_FILE" \
    -C "$SCRIPT_DIR" .

echo
echo "Backup created:"
echo "$BACKUP_FILE"
EOF

    cat > "$SERVER_DIR/configure.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROPERTIES="$SCRIPT_DIR/server.properties"

mkdir -p "$SCRIPT_DIR"

get_value() {
    local key="$1"
    local default="$2"

    if [[ -f "$PROPERTIES" ]]; then
        local value

        value="$(grep "^${key}=" "$PROPERTIES" 2>/dev/null |
            tail -n 1 |
            cut -d= -f2- || true)"

        if [[ -n "$value" ]]; then
            printf '%s' "$value"
            return
        fi
    fi

    printf '%s' "$default"
}

set_value() {
    local key="$1"
    local value="$2"

    touch "$PROPERTIES"

    if grep -q "^${key}=" "$PROPERTIES"; then
        sed -i "s|^${key}=.*|${key}=${value}|" "$PROPERTIES"
    else
        printf '%s=%s\n' "$key" "$value" >> "$PROPERTIES"
    fi
}

yes_no() {
    local question="$1"
    local default="$2"
    local answer

    if [[ "$default" == "true" ]]; then
        read -r -p "$question [Y/n]: " answer </dev/tty
        answer="${answer:-y}"
    else
        read -r -p "$question [y/N]: " answer </dev/tty
        answer="${answer:-n}"
    fi

    [[ "${answer,,}" == "y" || "${answer,,}" == "yes" ]]
}

choose_gamemode() {
    echo
    echo "Gamemode"
    echo "  1) Survival"
    echo "  2) Creative"
    echo "  3) Adventure"
    echo "  4) Spectator"

    local current="$1"
    local choice

    case "$current" in
        survival) echo "Current: Survival" ;;
        creative) echo "Current: Creative" ;;
        adventure) echo "Current: Adventure" ;;
        spectator) echo "Current: Spectator" ;;
    esac

    read -r -p "Choose [keep current]: " choice </dev/tty

    case "$choice" in
        1) set_value gamemode survival ;;
        2) set_value gamemode creative ;;
        3) set_value gamemode adventure ;;
        4) set_value gamemode spectator ;;
        "") ;;
        *) echo "Invalid choice." ;;
    esac
}

choose_difficulty() {
    echo
    echo "Difficulty"
    echo "  1) Peaceful"
    echo "  2) Easy"
    echo "  3) Normal"
    echo "  4) Hard"

    local current="$1"
    local choice

    echo "Current: $current"

    read -r -p "Choose [keep current]: " choice </dev/tty

    case "$choice" in
        1) set_value difficulty peaceful ;;
        2) set_value difficulty easy ;;
        3) set_value difficulty normal ;;
        4) set_value difficulty hard ;;
        "") ;;
        *) echo "Invalid choice." ;;
    esac
}

choose_distance() {
    local key="$1"
    local title="$2"
    local current="$3"

    echo
    echo "$title"
    echo "  1) 6"
    echo "  2) 8"
    echo "  3) 10"
    echo "  4) 12"
    echo "  5) 16"
    echo "  6) Custom"

    echo "Current: $current"

    local choice
    read -r -p "Choose [keep current]: " choice </dev/tty

    case "$choice" in
        1) set_value "$key" 6 ;;
        2) set_value "$key" 8 ;;
        3) set_value "$key" 10 ;;
        4) set_value "$key" 12 ;;
        5) set_value "$key" 16 ;;

        6)
            local custom
            read -r -p "Enter distance: " custom </dev/tty

            if [[ "$custom" =~ ^[0-9]+$ ]]; then
                set_value "$key" "$custom"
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
    local current_xms
    local current_xmx

    current_xms="$(get_value initial-ram 1G)"
    current_xmx="$(get_value maximum-ram 2G)"

    echo
    echo "Memory"
    echo "Current initial RAM: $current_xms"
    echo "Current maximum RAM: $current_xmx"
    echo

    read -r -p "New maximum RAM in GB [keep current]: " ram </dev/tty

    [[ -z "$ram" ]] && return

    if [[ ! "$ram" =~ ^[0-9]+$ ]] || (( ram < 1 )); then
        echo "Invalid RAM."
        return
    fi

    local initial=$((ram / 2))

    (( initial < 1 )) && initial=1

    set_value maximum-ram "${ram}G"
    set_value initial-ram "${initial}G"

    echo "Initial RAM: ${initial}G"
    echo "Maximum RAM: ${ram}G"
}

configure_server() {
    echo
    echo "Minecraft Server Configuration"
    echo

    echo "Current settings:"
    echo
    echo "  MOTD:                $(get_value motd 'A Minecraft Server')"
    echo "  Gamemode:            $(get_value gamemode survival)"
    echo "  Difficulty:          $(get_value difficulty easy)"
    echo "  Max players:         $(get_value max-players 20)"
    echo "  View distance:       $(get_value view-distance 10)"
    echo "  Simulation distance: $(get_value simulation-distance 10)"
    echo "  Port:                $(get_value server-port 25565)"
    echo "  PvP:                 $(get_value pvp true)"
    echo "  Command blocks:      $(get_value enable-command-block false)"
    echo "  Whitelist:            $(get_value white-list false)"
    echo "  Online mode:         $(get_value online-mode true)"
    echo "  Hardcore:             $(get_value hardcore false)"
    echo "  Force gamemode:      $(get_value force-gamemode false)"
    echo "  Spawn protection:    $(get_value spawn-protection 16)"
    echo "  Allow flight:        $(get_value allow-flight false)"
    echo "  Nether:              $(get_value allow-nether true)"
    echo "  Animals:             $(get_value spawn-animals true)"
    echo "  Monsters:            $(get_value spawn-monsters true)"
    echo "  NPCs:                $(get_value spawn-npcs true)"
    echo

    local motd
    read -r -p "MOTD [$(get_value motd 'A Minecraft Server')]: " motd </dev/tty

    [[ -n "$motd" ]] && set_value motd "$motd"

    choose_gamemode "$(get_value gamemode survival)"

    choose_difficulty "$(get_value difficulty easy)"

    local max_players
    read -r -p "Maximum players [$(get_value max-players 20)]: " max_players </dev/tty

    if [[ -n "$max_players" && "$max_players" =~ ^[0-9]+$ ]]; then
        set_value max-players "$max_players"
    fi

    choose_distance \
        view-distance \
        "View distance" \
        "$(get_value view-distance 10)"

    choose_distance \
        simulation-distance \
        "Simulation distance" \
        "$(get_value simulation-distance 10)"

    local port
    read -r -p "Server port [$(get_value server-port 25565)]: " port </dev/tty

    if [[ -n "$port" && "$port" =~ ^[0-9]+$ ]] &&
        (( port >= 1 && port <= 65535 ))
    then
        set_value server-port "$port"
    fi

    echo
    echo "Boolean settings"
    echo

    if yes_no "Enable PvP?" "$(get_value pvp true)"; then
        set_value pvp true
    else
        set_value pvp false
    fi

    if yes_no "Enable command blocks?" "$(get_value enable-command-block false)"; then
        set_value enable-command-block true
    else
        set_value enable-command-block false
    fi

    if yes_no "Enable whitelist?" "$(get_value white-list false)"; then
        set_value white-list true
    else
        set_value white-list false
    fi

    if yes_no "Enable online mode?" "$(get_value online-mode true)"; then
        set_value online-mode true
    else
        set_value online-mode false
    fi

    if yes_no "Enable hardcore?" "$(get_value hardcore false)"; then
        set_value hardcore true
    else
        set_value hardcore false
    fi

    if yes_no "Force gamemode?" "$(get_value force-gamemode false)"; then
        set_value force-gamemode true
    else
        set_value force-gamemode false
    fi

    if yes_no "Allow flight?" "$(get_value allow-flight false)"; then
        set_value allow-flight true
    else
        set_value allow-flight false
    fi

    if yes_no "Enable the Nether?" "$(get_value allow-nether true)"; then
        set_value allow-nether true
    else
        set_value allow-nether false
    fi

    if yes_no "Spawn animals?" "$(get_value spawn-animals true)"; then
        set_value spawn-animals true
    else
        set_value spawn-animals false
    fi

    if yes_no "Spawn monsters?" "$(get_value spawn-monsters true)"; then
        set_value spawn-monsters true
    else
        set_value spawn-monsters false
    fi

    if yes_no "Spawn NPCs?" "$(get_value spawn-npcs true)"; then
        set_value spawn-npcs true
    else
        set_value spawn-npcs false
    fi

    local spawn_protection
    read -r \
        -p "Spawn protection [$(get_value spawn-protection 16)]: " \
        spawn_protection </dev/tty

    if [[ -n "$spawn_protection" &&
          "$spawn_protection" =~ ^[0-9]+$ ]]
    then
        set_value spawn-protection "$spawn_protection"
    fi

    configure_ram

    echo
    echo "Configuration saved!"
    echo
    echo "Restart the server for changed settings to take effect."
}

configure_server
EOF

    cat > "$SERVER_DIR/update.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

API="https://fill.papermc.io/v3"
USER_AGENT="minecraft-server-tools/2.0.0 (https://github.com/TheOR3O/minecraft-server-tools)"

if screen -list | grep -q "\.minecraft[[:space:]]"; then
    echo "The Minecraft server is currently running."
    echo "Stop it before updating."
    exit 1
fi

if [[ ! -f server.jar ]]; then
    echo "server.jar was not found."
    exit 1
fi

VERSION="$(grep '^minecraft-version=' server.properties |
    cut -d= -f2- || true)"

if [[ -z "$VERSION" ]]; then
    echo "Minecraft version could not be determined."
    exit 1
fi

echo "Minecraft version: $VERSION"
echo "Checking Paper for updates..."
echo

DATA="$(
    curl \
        --fail \
        --silent \
        --show-error \
        --location \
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

CURRENT_BUILD="$(
    grep '^paper-build=' server.properties |
        cut -d= -f2- || true
)"

echo "Current build: ${CURRENT_BUILD:-unknown}"
echo "Latest build:  ${LATEST_BUILD:-unknown}"
echo

if [[ -z "$LATEST_BUILD" ]]; then
    echo "No stable Paper build was found."
    exit 1
fi

if [[ "$CURRENT_BUILD" == "$LATEST_BUILD" ]]; then
    echo "Paper is already up to date."
    exit 0
fi

if [[ -z "$CURRENT_BUILD" ]]; then
    echo "Current build is unknown."
else
    echo "A Paper update is available."
fi

read -r -p "Update Paper? [y/N]: " answer </dev/tty

case "${answer,,}" in
    y|yes) ;;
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

mkdir -p backups

DATE="$(date '+%Y-%m-%d_%H-%M-%S')"

cp server.jar "backups/server-build-${CURRENT_BUILD:-unknown}-${DATE}.jar"

TEMP="$(mktemp)"

trap 'rm -f "$TEMP"' EXIT

echo
echo "Downloading Paper $LATEST_BUILD..."

curl \
    --fail \
    --location \
    --progress-bar \
    --header "User-Agent: $USER_AGENT" \
    --output "$TEMP" \
    "$URL"

echo
echo "Verifying download..."

if [[ -n "$SHA256" ]]; then
    ACTUAL="$(sha256sum "$TEMP" | awk '{print $1}')"

    if [[ "$ACTUAL" != "$SHA256" ]]; then
        echo "Checksum verification failed."
        echo "The old server.jar has NOT been changed."
        exit 1
    fi

    echo "Checksum verified."
fi

mv "$TEMP" server.jar

chmod +x server.jar

if grep -q '^paper-build=' server.properties; then
    sed -i "s/^paper-build=.*/paper-build=$LATEST_BUILD/" server.properties
else
    printf 'paper-build=%s\n' "$LATEST_BUILD" >> server.properties
fi

echo
echo "Paper updated successfully."
echo "Old JAR backed up in:"
echo "  backups/"
EOF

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

write_properties() {
    cat > "$SERVER_DIR/server.properties" <<EOF
minecraft-version=$MINECRAFT_VERSION
paper-build=$PAPER_BUILD
initial-ram=$INITIAL_RAM
maximum-ram=$MAX_RAM
auto-restart=true

server-port=25565
motd=A Minecraft Server
gamemode=survival
difficulty=easy
max-players=20

online-mode=true
pvp=true
white-list=false
hardcore=false
force-gamemode=false
enable-command-block=false
allow-flight=false

view-distance=10
simulation-distance=10
spawn-protection=16

allow-nether=true
spawn-animals=true
spawn-monsters=true
spawn-npcs=true
EOF
}

write_readme() {
    cat > "$SERVER_DIR/README.txt" <<EOF
Minecraft Paper Server

Minecraft version:
$MINECRAFT_VERSION

Paper build:
$PAPER_BUILD

Java:
$(get_java_version)

Server directory:
$SERVER_DIR

RAM:
$INITIAL_RAM -> $MAX_RAM

Management commands:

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

Important:

Run configure.sh to change server settings.

Run update.sh to check for a newer stable Paper build.

Run backup.sh before making major changes.
EOF
}

show_summary() {
    header "Installation complete!"

    echo "Minecraft version : $MINECRAFT_VERSION"
    echo "Paper build       : $PAPER_BUILD"
    echo "Java              : $(get_java_version)"
    echo "Server directory  : $SERVER_DIR"
    echo "Initial RAM       : $INITIAL_RAM"
    echo "Maximum RAM       : $MAX_RAM"
    echo

    echo "Management scripts:"
    echo
    echo "  ./start.sh      Start server"
    echo "  ./stop.sh       Stop server"
    echo "  ./restart.sh    Restart server"
    echo "  ./console.sh    Open console"
    echo "  ./status.sh     Server status"
    echo "  ./configure.sh  Configure server"
    echo "  ./update.sh     Update Paper"
    echo "  ./backup.sh     Create backup"
    echo

    echo "To start:"
    echo
    echo "  cd \"$SERVER_DIR\""
    echo "  ./start.sh"
    echo
}

main() {
    clear 2>/dev/null || true

    header "Minecraft Paper Server Installer"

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

    local java
    java="$(required_java "$MINECRAFT_VERSION")"

    echo
    echo "Paper $MINECRAFT_VERSION requires Java $java."

    ensure_java "$java"

    choose_build

    choose_ram

    download_paper

    write_initial_eula

    write_properties

    create_management_scripts

    write_readme

    show_summary
}

main "$@"
```
