#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_VERSION="1.1.0"

PAPER_API="https://fill.papermc.io/v3"
PAPER_USER_AGENT="minecraft-server-tools/${SCRIPT_VERSION} (https://github.com/TheOR3O/minecraft-server-tools)"

CURRENT_USER="$(id -un)"
HOME_DIR="$HOME"

SERVER_DIR=""
SERVER_JAR=""
MINECRAFT_VERSION=""
PAPER_BUILD=""
PAPER_DOWNLOAD_URL=""
PAPER_SHA256=""

MAX_RAM=""
INITIAL_RAM=""

SERVER_PORT="25565"
AUTO_RESTART="true"

PACKAGE_MANAGER=""

TEMP_DIR=""
CLEANUP_DONE="false"

trap 'cleanup' EXIT

cleanup() {
    if [[ "$CLEANUP_DONE" == "true" ]]; then
        return
    fi

    CLEANUP_DONE="true"

    if [[ -n "$TEMP_DIR" && -d "$TEMP_DIR" ]]; then
        rm -rf "$TEMP_DIR"
    fi
}

error() {
    printf '\nError: %s\n' "$*" >&2
    exit 1
}

header() {
    printf '\n%s\n\n' "$1"
}

command_exists() {
    command -v "$1" >/dev/null 2>&1
}

prompt() {
    local variable="$1"
    local message="$2"
    local default="${3:-}"

    if [[ -n "$default" ]]; then
        read -r -p "$message [$default]: " "$variable" </dev/tty
        eval "$variable=\"\${$variable:-\$default}\""
    else
        read -r -p "$message" "$variable" </dev/tty
    fi
}

ask_yes_no() {
    local question="$1"
    local default="$2"
    local answer

    while true; do
        if [[ "$default" == "true" ]]; then
            read -r -p "$question [Y/n] " answer </dev/tty
            answer="${answer:-y}"
        else
            read -r -p "$question [y/N] " answer </dev/tty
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
        PACKAGE_MANAGER=""
    fi
}

install_packages() {
    local packages=("$@")

    detect_package_manager

    [[ -n "$PACKAGE_MANAGER" ]] || error \
        "No supported package manager was found."

    case "$PACKAGE_MANAGER" in
        apt)
            sudo apt-get update -qq
            sudo DEBIAN_FRONTEND=noninteractive \
                apt-get install -y -qq "${packages[@]}"
            ;;

        dnf)
            sudo dnf install -y -q "${packages[@]}"
            ;;

        yum)
            sudo yum install -y -q "${packages[@]}"
            ;;

        pacman)
            sudo pacman -Sy --noconfirm "${packages[@]}"
            ;;

        zypper)
            sudo zypper --non-interactive install "${packages[@]}"
            ;;
    esac
}

install_base_dependencies() {
    local missing=()

    command_exists curl || missing+=("curl")
    command_exists jq || missing+=("jq")
    command_exists screen || missing+=("screen")

    if [[ "${#missing[@]}" -eq 0 ]]; then
        return
    fi

    header "Installing required software"

    echo "Installing: ${missing[*]}"

    install_packages "${missing[@]}"

    command_exists curl || error "curl could not be installed."
    command_exists jq || error "jq could not be installed."
    command_exists screen || error "screen could not be installed."
}

get_java_major() {
    if ! command_exists java; then
        echo "0"
        return
    fi

    local version
    version="$(java -version 2>&1 | head -n 1 || true)"

    if [[ "$version" =~ \"([0-9]+)\" ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi

    echo "0"
}

install_java_debian() {
    local required="$1"

    if (( required == 25 )); then
        if ! command_exists wget; then
            install_packages wget
        fi

        if ! command_exists gpg; then
            install_packages gnupg
        fi

        if ! command_exists ca-certificates; then
            install_packages ca-certificates
        fi

        if ! command_exists apt-transport-https; then
            install_packages apt-transport-https
        fi

        sudo mkdir -p /usr/share/keyrings

        wget -qO- \
            https://apt.corretto.aws/corretto.key |
            sudo gpg \
                --dearmor \
                -o /usr/share/keyrings/corretto-keyring.gpg

        echo \
            "deb [signed-by=/usr/share/keyrings/corretto-keyring.gpg] https://apt.corretto.aws stable main" |
            sudo tee /etc/apt/sources.list.d/corretto.list \
            >/dev/null

        sudo apt-get update -qq

        sudo DEBIAN_FRONTEND=noninteractive \
            apt-get install -y -qq \
            java-25-amazon-corretto-jdk \
            libxi6 \
            libxtst6 \
            libxrender1
    else
        sudo apt-get update -qq

        sudo DEBIAN_FRONTEND=noninteractive \
            apt-get install -y -qq \
            openjdk-21-jre
    fi
}

install_java() {
    local required="$1"

    header "Installing Java $required"

    detect_package_manager

    case "$PACKAGE_MANAGER" in
        apt)
            install_java_debian "$required"
            ;;

        dnf)
            if (( required == 25 )); then
                sudo rpm --import \
                    https://yum.corretto.aws/corretto.key

                sudo curl \
                    -fsSL \
                    -o /etc/yum.repos.d/corretto.repo \
                    https://yum.corretto.aws/corretto.repo

                sudo dnf install -y \
                    java-25-amazon-corretto-devel
            else
                sudo dnf install -y java-21-openjdk
            fi
            ;;

        yum)
            if (( required == 25 )); then
                sudo rpm --import \
                    https://yum.corretto.aws/corretto.key

                sudo curl \
                    -fsSL \
                    -o /etc/yum.repos.d/corretto.repo \
                    https://yum.corretto.aws/corretto.repo

                sudo yum install -y \
                    java-25-amazon-corretto-devel
            else
                sudo yum install -y java-21-openjdk
            fi
            ;;

        pacman)
            if (( required == 25 )); then
                sudo pacman -Sy --noconfirm \
                    jdk-openjdk
            else
                sudo pacman -Sy --noconfirm \
                    jre21-openjdk
            fi
            ;;

        zypper)
            if (( required == 25 )); then
                sudo zypper --non-interactive \
                    install java-25-openjdk
            else
                sudo zypper --non-interactive \
                    install java-21-openjdk
            fi
            ;;

        *)
            error "Could not determine a supported package manager."
            ;;
    esac
}

ensure_java() {
    local required="$1"
    local installed

    installed="$(get_java_major)"

    if (( installed >= required )); then
        echo "Java $installed detected."
        return
    fi

    if (( installed > 0 )); then
        echo "Java $installed detected."
        echo "Java $required is required."
    else
        echo "Java is not installed."
    fi

    install_java "$required"

    installed="$(get_java_major)"

    if (( installed < required )); then
        error "Java $required could not be detected after installation."
    fi

    echo "Java $installed is ready."
}

required_java_for_version() {
    local version="$1"

    if [[ "$version" =~ ^26\. ]]; then
        echo "25"
        return
    fi

    if [[ "$version" =~ ^1\.(20|21)(\.|$) ]]; then
        echo "21"
        return
    fi

    if [[ "$version" =~ ^1\.(17|18|19)(\.|$) ]]; then
        echo "17"
        return
    fi

    if [[ "$version" =~ ^1\.16\.5 ]]; then
        echo "16"
        return
    fi

    if [[ "$version" =~ ^1\.(12|13|14|15)(\.|$) ]]; then
        echo "11"
        return
    fi

    if [[ "$version" =~ ^1\.(7|8|9|10|11)(\.|$) ]]; then
        echo "8"
        return
    fi

    echo "25"
}

choose_server_directory() {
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
            read -r -p "Enter server directory: " SERVER_DIR </dev/tty

            [[ -n "$SERVER_DIR" ]] || error \
                "No directory was entered."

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

    echo
    echo "Server directory:"
    echo "  $SERVER_DIR"

    mkdir -p "$SERVER_DIR"

    SERVER_JAR="$SERVER_DIR/server.jar"

    # Create the EULA silently.
    printf 'eula=true\n' > "$SERVER_DIR/eula.txt"
}

get_paper_project() {
    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        --header "User-Agent: $PAPER_USER_AGENT" \
        "$PAPER_API/projects/paper"
}

get_paper_builds() {
    local version="$1"

    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        --header "User-Agent: $PAPER_USER_AGENT" \
        "$PAPER_API/projects/paper/versions/$version/builds"
}

choose_paper_version() {
    header "Paper version"

    echo "Getting available Minecraft versions..."

    local project_json

    project_json="$(get_paper_project)" || error \
        "Could not contact the Paper downloads service."

    mapfile -t versions < <(
        printf '%s' "$project_json" |
            jq -r '
                .versions
                | to_entries[]
                | .value[]
            ' |
            sort -V -r
    )

    [[ "${#versions[@]}" -gt 0 ]] || error \
        "No Paper versions were returned."

    echo
    echo "  1) Latest Minecraft version"
    echo "  2) Choose a Minecraft version"
    echo "  3) Enter version manually"
    echo

    local choice

    read -r -p "Choose [1]: " choice </dev/tty
    choice="${choice:-1}"

    case "$choice" in
        1)
            MINECRAFT_VERSION="${versions[0]}"
            ;;

        2)
            echo
            echo "Recent versions:"
            echo

            local limit="${#versions[@]}"

            (( limit > 30 )) && limit=30

            local i

            for ((i=0; i<limit; i++)); do
                printf "  %2d) %s\n" \
                    "$((i + 1))" \
                    "${versions[$i]}"
            done

            echo

            local selected

            read -r \
                -p "Enter version number: " \
                selected </dev/tty

            [[ "$selected" =~ ^[0-9]+$ ]] || error \
                "Invalid version number."

            local index=$((selected - 1))

            (( index >= 0 && index < limit )) || error \
                "Invalid version number."

            MINECRAFT_VERSION="${versions[$index]}"
            ;;

        3)
            read -r \
                -p "Enter Minecraft version: " \
                MINECRAFT_VERSION </dev/tty

            [[ -n "$MINECRAFT_VERSION" ]] || error \
                "No Minecraft version entered."
            ;;

        *)
            error "Invalid choice."
            ;;
    esac

    echo
    echo "Selected Minecraft version:"
    echo "  $MINECRAFT_VERSION"
}

choose_paper_build() {
    header "Paper build"

    echo "Getting available builds..."

    local builds_json

    builds_json="$(get_paper_builds "$MINECRAFT_VERSION")" ||
        error "Could not get Paper builds for $MINECRAFT_VERSION."

    mapfile -t build_ids < <(
        printf '%s' "$builds_json" |
            jq -r '
                map(select(.channel == "STABLE"))
                | .[]
                | .id
            '
    )

    [[ "${#build_ids[@]}" -gt 0 ]] || error \
        "No stable Paper builds were found for $MINECRAFT_VERSION."

    echo
    echo "  1) Latest stable build"
    echo "  2) Choose a build"
    echo

    local choice

    read -r -p "Choose [1]: " choice </dev/tty
    choice="${choice:-1}"

    case "$choice" in
        1)
            PAPER_BUILD="${build_ids[0]}"
            ;;

        2)
            echo
            echo "Recent stable builds:"
            echo

            local limit="${#build_ids[@]}"

            (( limit > 20 )) && limit=20

            local i

            for ((i=0; i<limit; i++)); do
                printf "  %s\n" "${build_ids[$i]}"
            done

            echo

            read -r \
                -p "Enter build number: " \
                PAPER_BUILD </dev/tty

            [[ "$PAPER_BUILD" =~ ^[0-9]+$ ]] || error \
                "Invalid build number."

            local found=false

            for build in "${build_ids[@]}"; do
                if [[ "$build" == "$PAPER_BUILD" ]]; then
                    found=true
                    break
                fi
            done

            [[ "$found" == "true" ]] || error \
                "That stable Paper build does not exist."
            ;;

        *)
            error "Invalid choice."
            ;;
    esac

    PAPER_DOWNLOAD_URL="$(
        printf '%s' "$builds_json" |
            jq -r \
            --argjson build "$PAPER_BUILD" '
                .[]
                | select(.id == $build)
                | select(.channel == "STABLE")
                | .downloads["server:default"].url
            ' |
            head -n 1
    )"

    PAPER_SHA256="$(
        printf '%s' "$builds_json" |
            jq -r \
            --argjson build "$PAPER_BUILD" '
                .[]
                | select(.id == $build)
                | select(.channel == "STABLE")
                | .downloads["server:default"].checksums.sha256
            ' |
            head -n 1
    )"

    [[ -n "$PAPER_DOWNLOAD_URL" ]] &&
        [[ "$PAPER_DOWNLOAD_URL" != "null" ]] ||
        error "Paper did not provide a download URL."

    echo
    echo "Selected Paper build:"
    echo "  $PAPER_BUILD"
}

choose_ram() {
    header "Memory"

    echo "Choose maximum RAM."
    echo "Initial RAM will automatically be 50% of maximum."
    echo

    echo "  1) 1G"
    echo "  2) 2G"
    echo "  3) 3G"
    echo "  4) 4G"
    echo "  5) 5G"
    echo "  6) 6G"
    echo "  7) 8G"
    echo "  8) 10G"
    echo "  9) 12G"
    echo " 10) 16G"
    echo " 11) Custom"
    echo

    local choice

    read -r -p "Maximum RAM [2]: " choice </dev/tty
    choice="${choice:-2}"

    case "$choice" in
        1) MAX_RAM="1G" ;;
        2) MAX_RAM="2G" ;;
        3) MAX_RAM="3G" ;;
        4) MAX_RAM="4G" ;;
        5) MAX_RAM="5G" ;;
        6) MAX_RAM="6G" ;;
        7) MAX_RAM="8G" ;;
        8) MAX_RAM="10G" ;;
        9) MAX_RAM="12G" ;;
        10) MAX_RAM="16G" ;;

        11)
            read -r \
                -p "Maximum RAM (example: 8G or 8192M): " \
                MAX_RAM </dev/tty
            ;;

        *)
            error "Invalid RAM choice."
            ;;
    esac

    if [[ "$MAX_RAM" =~ ^([0-9]+)[Gg]$ ]]; then
        local gb="${BASH_REMATCH[1]}"
        local initial=$((gb / 2))

        if (( initial < 1 )); then
            INITIAL_RAM="512M"
        else
            INITIAL_RAM="${initial}G"
        fi

    elif [[ "$MAX_RAM" =~ ^([0-9]+)[Mm]$ ]]; then
        local mb="${BASH_REMATCH[1]}"
        local initial=$((mb / 2))

        if (( initial < 512 )); then
            INITIAL_RAM="512M"
        else
            INITIAL_RAM="${initial}M"
        fi
    else
        error "Invalid RAM format."
    fi

    echo
    echo "Initial RAM:"
    echo "  $INITIAL_RAM"

    echo
    echo "Maximum RAM:"
    echo "  $MAX_RAM"
}

configure_startup() {
    header "Startup"

    if ask_yes_no \
        "Automatically restart the server after it exits?" \
        true
    then
        AUTO_RESTART="true"
    else
        AUTO_RESTART="false"
    fi
}

configure_network() {
    header "Network"

    local port

    while true; do
        read -r \
            -p "Minecraft port [25565]: " \
            port </dev/tty

        port="${port:-25565}"

        if [[ "$port" =~ ^[0-9]+$ ]] &&
            (( port >= 1 && port <= 65535 ))
        then
            SERVER_PORT="$port"
            break
        fi

        echo "Invalid port. Use a number from 1 to 65535."
    done
}

configure_properties() {
    header "Server properties"

    local motd
    local max_players
    local difficulty
    local gamemode
    local pvp
    local command_blocks
    local whitelist
    local view_distance
    local simulation_distance

    read -r \
        -p "Server MOTD [A Minecraft Server]: " \
        motd </dev/tty

    motd="${motd:-A Minecraft Server}"

    read -r \
        -p "Maximum players [20]: " \
        max_players </dev/tty

    max_players="${max_players:-20}"

    read -r \
        -p "Difficulty [easy]: " \
        difficulty </dev/tty

    difficulty="${difficulty:-easy}"

    read -r \
        -p "Gamemode [survival]: " \
        gamemode </dev/tty

    gamemode="${gamemode:-survival}"

    if ask_yes_no "Enable PvP?" true; then
        pvp="true"
    else
        pvp="false"
    fi

    if ask_yes_no "Enable command blocks?" false; then
        command_blocks="true"
    else
        command_blocks="false"
    fi

    if ask_yes_no "Enable whitelist?" false; then
        whitelist="true"
    else
        whitelist="false"
    fi

    read -r \
        -p "View distance [10]: " \
        view_distance </dev/tty

    view_distance="${view_distance:-10}"

    read -r \
        -p "Simulation distance [10]: " \
        simulation_distance </dev/tty

    simulation_distance="${simulation_distance:-10}"

    cat > "$SERVER_DIR/server.properties" <<EOF
server-port=$SERVER_PORT
motd=$motd
difficulty=$difficulty
gamemode=$gamemode
max-players=$max_players
online-mode=true
pvp=$pvp
spawn-protection=16
view-distance=$view_distance
simulation-distance=$simulation_distance
enable-command-block=$command_blocks
allow-flight=false
white-list=$whitelist
EOF
}

download_paper() {
    header "Downloading Paper"

    TEMP_DIR="$(mktemp -d)"

    local temporary_file="$TEMP_DIR/server.jar"

    echo "Paper $MINECRAFT_VERSION build $PAPER_BUILD"
    echo

    curl \
        --fail \
        --location \
        --progress-bar \
        --header "User-Agent: $PAPER_USER_AGENT" \
        --output "$temporary_file" \
        "$PAPER_DOWNLOAD_URL"

    echo

    if [[ -n "$PAPER_SHA256" && "$PAPER_SHA256" != "null" ]]; then
        echo "Verifying download..."

        local actual_sha256

        actual_sha256="$(
            sha256sum "$temporary_file" |
                awk '{print $1}'
        )"

        if [[ "$actual_sha256" != "$PAPER_SHA256" ]]; then
            error "Paper download checksum verification failed."
        fi

        echo "Checksum verified."
    fi

    mv "$temporary_file" "$SERVER_JAR"

    chmod +x "$SERVER_JAR"

    TEMP_DIR=""
}

create_scripts() {
    header "Creating server scripts"

    mkdir -p "$SERVER_DIR/logs"

    cat > "$SERVER_DIR/start.sh" <<EOF
#!/usr/bin/env bash

SERVER_DIR="$SERVER_DIR"
SCREEN_NAME="minecraft"

cd "\$SERVER_DIR" || exit 1

if screen -list | grep -q "\\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is already running."
    exit 0
fi

screen -dmS "\$SCREEN_NAME" bash -c '
while true; do
    java -Xms$INITIAL_RAM -Xmx$MAX_RAM -jar server.jar --nogui

    EXIT_CODE=\$?

    if [ "$AUTO_RESTART" != "true" ]; then
        break
    fi

    echo "Server exited with code \$EXIT_CODE."
    echo "Restarting in 5 seconds..."
    sleep 5
done
'

echo "Minecraft server started."
echo "Use ./console.sh to attach to the console."
EOF

    cat > "$SERVER_DIR/stop.sh" <<'EOF'
#!/usr/bin/env bash

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 0
fi

screen -S "$SCREEN_NAME" -X stuff "stop$(printf '\r')"

echo "Stop command sent."

for i in {1..60}; do
    if ! screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
        echo "Minecraft server stopped."
        exit 0
    fi

    sleep 1
done

echo "Server did not stop within 60 seconds."
EOF

    cat > "$SERVER_DIR/restart.sh" <<EOF
#!/usr/bin/env bash

"$SERVER_DIR/stop.sh"

sleep 2

"$SERVER_DIR/start.sh"
EOF

    cat > "$SERVER_DIR/console.sh" <<'EOF'
#!/usr/bin/env bash

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 1
fi

screen -r "$SCREEN_NAME"
EOF

    cat > "$SERVER_DIR/status.sh" <<'EOF'
#!/usr/bin/env bash

SCREEN_NAME="minecraft"

if screen -list | grep -q "\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server: RUNNING"
    screen -list | grep "\.${SCREEN_NAME}[[:space:]]"
else
    echo "Minecraft server: STOPPED"
fi
EOF

    chmod +x \
        "$SERVER_DIR/start.sh" \
        "$SERVER_DIR/stop.sh" \
        "$SERVER_DIR/restart.sh" \
        "$SERVER_DIR/console.sh" \
        "$SERVER_DIR/status.sh"
}

create_readme() {
    cat > "$SERVER_DIR/README.txt" <<EOF
Minecraft Paper Server

Minecraft version: $MINECRAFT_VERSION
Paper build: $PAPER_BUILD

Server directory:
$SERVER_DIR

Initial RAM: $INITIAL_RAM
Maximum RAM: $MAX_RAM

Server port: $SERVER_PORT
Automatic restart: $AUTO_RESTART

Scripts:

start.sh
Start the server.

stop.sh
Stop the server.

restart.sh
Restart the server.

console.sh
Attach to the Minecraft console.

status.sh
Check whether the server is running.
EOF
}

show_summary() {
    header "Installation complete"

    echo "Minecraft version : $MINECRAFT_VERSION"
    echo "Paper build       : $PAPER_BUILD"
    echo "Server directory  : $SERVER_DIR"
    echo "Initial RAM       : $INITIAL_RAM"
    echo "Maximum RAM       : $MAX_RAM"
    echo "Server port       : $SERVER_PORT"
    echo "Automatic restart : $AUTO_RESTART"

    echo
    echo "Start:"
    echo "  cd \"$SERVER_DIR\""
    echo "  ./start.sh"

    echo
    echo "Console:"
    echo "  ./console.sh"

    echo
    echo "Stop:"
    echo "  ./stop.sh"

    echo
    echo "Status:"
    echo "  ./status.sh"

    echo
    echo "Server installed successfully!"
}

main() {
    header "Minecraft Paper Server Installer"

    echo "Linux Edition"
    echo "Version: $SCRIPT_VERSION"
    echo

    echo "Current user: $CURRENT_USER"
    echo "Home directory: $HOME_DIR"

    install_base_dependencies

    choose_server_directory

    choose_paper_version

    local required_java

    required_java="$(required_java_for_version "$MINECRAFT_VERSION")"

    ensure_java "$required_java"

    choose_paper_build

    choose_ram

    configure_startup

    configure_network

    configure_properties

    download_paper

    create_scripts

    create_readme

    show_summary
}

main "$@"
