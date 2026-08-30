#!/usr/bin/env bash

set -euo pipefail

PAPER_API="https://api.papermc.io/v2"

SCRIPT_VERSION="1.0.0"

CURRENT_USER="$(id -un)"
HOME_DIR="$HOME"

SERVER_DIR=""
SERVER_JAR=""
MINECRAFT_VERSION=""
PAPER_BUILD=""
MAX_RAM=""
INITIAL_RAM=""
SERVER_PORT="25565"

AUTO_RESTART="true"
NO_GUI="true"

PACKAGE_MANAGER=""

print_header() {
    printf '\n%s\n\n' "$1"
}

print_error() {
    printf '\nError: %s\n' "$1" >&2
}

pause() {
    read -r -p "Press Enter to continue..."
}

ask_yes_no() {
    local question="$1"
    local default="$2"
    local answer

    while true; do
        if [[ "$default" == "true" ]]; then
            read -r -p "$question [Y/n] " answer
            answer="${answer:-y}"
        else
            read -r -p "$question [y/N] " answer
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

command_exists() {
    command -v "$1" >/dev/null 2>&1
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

install_package() {
    local package="$1"

    detect_package_manager

    case "$PACKAGE_MANAGER" in
        apt)
            sudo apt-get update
            sudo apt-get install -y "$package"
            ;;
        dnf)
            sudo dnf install -y "$package"
            ;;
        yum)
            sudo yum install -y "$package"
            ;;
        pacman)
            sudo pacman -Sy --noconfirm "$package"
            ;;
        zypper)
            sudo zypper --non-interactive install "$package"
            ;;
        *)
            print_error "Could not find a supported package manager."
            exit 1
            ;;
    esac
}

install_java() {
    print_header "Installing Java"

    echo "Java 21 or newer is required by this installer."
    echo "Java was not detected, so it will be installed automatically."
    echo

    detect_package_manager

    case "$PACKAGE_MANAGER" in
        apt)
            sudo apt-get update
            sudo apt-get install -y openjdk-21-jre-headless
            ;;
        dnf)
            sudo dnf install -y java-21-openjdk-headless
            ;;
        yum)
            sudo yum install -y java-21-openjdk-headless
            ;;
        pacman)
            sudo pacman -Sy --noconfirm jre21-openjdk
            ;;
        zypper)
            sudo zypper --non-interactive install java-21-openjdk-headless
            ;;
        *)
            print_error "Could not automatically install Java."
            echo
            echo "Supported package managers:"
            echo "  apt"
            echo "  dnf"
            echo "  yum"
            echo "  pacman"
            echo "  zypper"
            exit 1
            ;;
    esac
}

get_java_major() {
    if ! command_exists java; then
        echo "0"
        return
    fi

    local version

    version="$(java -version 2>&1 | head -n 1 || true)"

    if [[ "$version" =~ \"([0-9]+)\. ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi

    if [[ "$version" =~ \"([0-9]+)\" ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi

    if [[ "$version" =~ ([0-9]+)\. ]]; then
        echo "${BASH_REMATCH[1]}"
        return
    fi

    echo "0"
}

check_java() {
    local java_major

    java_major="$(get_java_major)"

    if [[ "$java_major" -lt 21 ]]; then
        install_java
        java_major="$(get_java_major)"
    fi

    if [[ "$java_major" -lt 21 ]]; then
        print_error "Java 21 or newer could not be detected after installation."
        exit 1
    fi

    echo "Java $java_major detected."
}

check_screen() {
    if command_exists screen; then
        return
    fi

    print_header "Installing screen"

    echo "screen is required for the server console."
    echo "Installing it automatically..."

    install_package screen

    if ! command_exists screen; then
        print_error "screen could not be installed."
        exit 1
    fi
}

get_json() {
    local url="$1"

    curl \
        --fail \
        --silent \
        --show-error \
        --location \
        "$url"
}

download_file() {
    local url="$1"
    local destination="$2"

    echo
    echo "Downloading:"
    echo "$url"
    echo

    curl \
        --fail \
        --location \
        --progress-bar \
        --output "$destination" \
        "$url"

    echo
    echo "Download complete."
}

calculate_initial_ram() {
    local maximum="$1"
    local number
    local unit

    number="${maximum%[GgMm]}"
    unit="${maximum: -1}"

    if [[ "$unit" == "G" || "$unit" == "g" ]]; then
        local initial=$((number / 2))

        if [[ "$initial" -lt 1 ]]; then
            initial="512M"
        else
            initial="${initial}G"
        fi

        echo "$initial"
        return
    fi

    if [[ "$unit" == "M" || "$unit" == "m" ]]; then
        local initial=$((number / 2))

        if [[ "$initial" -lt 512 ]]; then
            initial="512M"
        else
            initial="${initial}M"
        fi

        echo "$initial"
        return
    fi

    print_error "Invalid RAM format."
    exit 1
}

validate_ram() {
    local ram="$1"

    if [[ "$ram" =~ ^[0-9]+[Gg]$ ]]; then
        return 0
    fi

    if [[ "$ram" =~ ^[0-9]+[Mm]$ ]]; then
        return 0
    fi

    return 1
}

validate_port() {
    local port="$1"

    if ! [[ "$port" =~ ^[0-9]+$ ]]; then
        return 1
    fi

    if (( port < 1 || port > 65535 )); then
        return 1
    fi

    return 0
}

choose_server_directory() {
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

            if [[ -z "$SERVER_DIR" ]]; then
                print_error "No directory was entered."
                exit 1
            fi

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
            print_error "Invalid choice."
            exit 1
            ;;
    esac

    SERVER_DIR="$(realpath -m "$SERVER_DIR")"

    echo
    echo "Server directory:"
    echo "  $SERVER_DIR"

    mkdir -p "$SERVER_DIR"

    SERVER_JAR="$SERVER_DIR/server.jar"

    # Create the EULA immediately and silently.
    printf 'eula=true\n' > "$SERVER_DIR/eula.txt"
}

choose_paper_version() {
    print_header "Paper version"

    echo "Getting available Minecraft versions..."

    local versions_json
    versions_json="$(get_json "$PAPER_API/projects/paper")"

    mapfile -t versions < <(
        printf '%s' "$versions_json" |
        python3 -c '
import json
import sys

data = json.load(sys.stdin)

for version in data.get("versions", []):
    print(version)
'
    )

    if [[ "${#versions[@]}" -eq 0 ]]; then
        print_error "No Paper versions were returned."
        exit 1
    fi

    echo
    echo "  1) Latest Minecraft version"
    echo "  2) Choose a Minecraft version"
    echo "  3) Enter version manually"
    echo

    local choice

    read -r -p "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            MINECRAFT_VERSION="${versions[-1]}"
            ;;
        2)
            echo
            echo "Recent Paper versions:"
            echo

            local start=0

            if (( ${#versions[@]} > 30 )); then
                start=$((${#versions[@]} - 30))
            fi

            local display_number=1
            local i

            for ((i=start; i<${#versions[@]}; i++)); do
                printf "  %2d) %s\n" "$display_number" "${versions[$i]}"
                ((display_number++))
            done

            echo

            local selected

            read -r -p "Enter version number: " selected

            if ! [[ "$selected" =~ ^[0-9]+$ ]]; then
                print_error "Invalid version number."
                exit 1
            fi

            local index=$((start + selected - 1))

            if (( index < start || index >= ${#versions[@]} )); then
                print_error "Invalid version number."
                exit 1
            fi

            MINECRAFT_VERSION="${versions[$index]}"
            ;;
        3)
            read -r -p "Enter Minecraft version: " MINECRAFT_VERSION

            if [[ -z "$MINECRAFT_VERSION" ]]; then
                print_error "No Minecraft version entered."
                exit 1
            fi
            ;;
        *)
            print_error "Invalid choice."
            exit 1
            ;;
    esac

    echo
    echo "Selected Minecraft version:"
    echo "  $MINECRAFT_VERSION"
}

choose_paper_build() {
    print_header "Paper build"

    echo "Getting available builds..."

    local builds_json

    builds_json="$(
        get_json \
        "$PAPER_API/projects/paper/versions/$MINECRAFT_VERSION"
    )"

    mapfile -t builds < <(
        printf '%s' "$builds_json" |
        python3 -c '
import json
import sys

data = json.load(sys.stdin)

for build in data.get("builds", []):
    print(build)
'
    )

    if [[ "${#builds[@]}" -eq 0 ]]; then
        print_error "No Paper builds were found for $MINECRAFT_VERSION."
        exit 1
    fi

    echo
    echo "  1) Latest build"
    echo "  2) Choose a build"
    echo

    local choice

    read -r -p "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            PAPER_BUILD="${builds[-1]}"
            ;;
        2)
            echo
            echo "Recent builds:"
            echo

            local start=0

            if (( ${#builds[@]} > 20 )); then
                start=$((${#builds[@]} - 20))
            fi

            local i

            for ((i=start; i<${#builds[@]}; i++)); do
                echo "  ${builds[$i]}"
            done

            echo

            read -r -p "Enter build number: " PAPER_BUILD

            if ! [[ "$PAPER_BUILD" =~ ^[0-9]+$ ]]; then
                print_error "Invalid build number."
                exit 1
            fi

            local found=false

            for build in "${builds[@]}"; do
                if [[ "$build" == "$PAPER_BUILD" ]]; then
                    found=true
                    break
                fi
            done

            if [[ "$found" != "true" ]]; then
                print_error "That Paper build does not exist."
                exit 1
            fi
            ;;
        *)
            print_error "Invalid choice."
            exit 1
            ;;
    esac

    echo
    echo "Selected Paper build:"
    echo "  $PAPER_BUILD"
}

choose_ram() {
    print_header "Memory"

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

    read -r -p "Maximum RAM [2]: " choice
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
            read -r -p "Maximum RAM (example: 8G or 8192M): " MAX_RAM
            ;;
        *)
            print_error "Invalid RAM choice."
            exit 1
            ;;
    esac

    if ! validate_ram "$MAX_RAM"; then
        print_error "Invalid RAM format."
        exit 1
    fi

    INITIAL_RAM="$(calculate_initial_ram "$MAX_RAM")"

    echo
    echo "Initial RAM:"
    echo "  $INITIAL_RAM"

    echo
    echo "Maximum RAM:"
    echo "  $MAX_RAM"
}

configure_startup() {
    print_header "Startup"

    if ask_yes_no \
        "Automatically restart the server after it exits?" \
        true
    then
        AUTO_RESTART="true"
    else
        AUTO_RESTART="false"
    fi

    NO_GUI="true"
}

configure_network() {
    print_header "Network"

    while true; do
        read -r -p "Minecraft port [25565]: " SERVER_PORT
        SERVER_PORT="${SERVER_PORT:-25565}"

        if validate_port "$SERVER_PORT"; then
            break
        fi

        echo "Invalid port. Use a number from 1 to 65535."
    done
}

configure_properties() {
    print_header "Server properties"

    local motd
    local max_players
    local difficulty
    local gamemode
    local pvp
    local command_blocks
    local whitelist
    local view_distance
    local simulation_distance

    read -r -p "Server MOTD [A Minecraft Server]: " motd
    motd="${motd:-A Minecraft Server}"

    read -r -p "Maximum players [20]: " max_players
    max_players="${max_players:-20}"

    read -r -p "Difficulty [easy]: " difficulty
    difficulty="${difficulty:-easy}"

    read -r -p "Gamemode [survival]: " gamemode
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

    read -r -p "View distance [10]: " view_distance
    view_distance="${view_distance:-10}"

    read -r -p "Simulation distance [10]: " simulation_distance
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

create_scripts() {
    print_header "Creating server scripts"

    mkdir -p "$SERVER_DIR/logs"

    cat > "$SERVER_DIR/start.sh" <<EOF
#!/usr/bin/env bash

SERVER_DIR="$SERVER_DIR"
SCREEN_NAME="minecraft"

if screen -list | grep -q "\\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is already running."
    exit 0
fi

cd "\$SERVER_DIR" || exit 1

screen -dmS "\$SCREEN_NAME" bash -c '
while true; do
    java -Xms$INITIAL_RAM -Xmx$MAX_RAM -jar server.jar --nogui

    EXIT_CODE=\$?

    echo
    echo "Minecraft server exited with code \$EXIT_CODE."

    if [ "$AUTO_RESTART" != "true" ]; then
        break
    fi

    echo "Restarting in 5 seconds..."
    sleep 5
done
'

echo "Minecraft server started."
echo "Use ./console.sh to open the console."
EOF

    cat > "$SERVER_DIR/stop.sh" <<EOF
#!/usr/bin/env bash

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 0
fi

screen -S "\$SCREEN_NAME" -X stuff "stop$(printf '\\r')"

echo "Stop command sent."

for i in {1..60}; do
    if ! screen -list | grep -q "\\.${SCREEN_NAME}[[:space:]]"; then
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

    cat > "$SERVER_DIR/console.sh" <<EOF
#!/usr/bin/env bash

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\\.${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 1
fi

screen -r "\$SCREEN_NAME"
EOF

    cat > "$SERVER_DIR/status.sh" <<EOF
#!/usr/bin/env bash

SCREEN_NAME="minecraft"

if screen -list | grep -q "\\.${SCREEN_NAME}[[:space:]]"; then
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
======================

Minecraft version:
$MINECRAFT_VERSION

Paper build:
$PAPER_BUILD

Server directory:
$SERVER_DIR

Initial RAM:
$INITIAL_RAM

Maximum RAM:
$MAX_RAM

Server port:
$SERVER_PORT

Automatic restart:
$AUTO_RESTART

Generated scripts:

start.sh
    Start the server.

stop.sh
    Gracefully stop the server.

restart.sh
    Restart the server.

console.sh
    Attach to the Minecraft console.

status.sh
    Check whether the server is running.

server.jar
    Paper server.

eula.txt
    Minecraft EULA.

server.properties
    Minecraft server configuration.

logs/
    Server logs.
EOF
}

download_paper() {
    print_header "Downloading Paper"

    local download_url
    local temporary_file

    download_url="$PAPER_API/projects/paper/versions/$MINECRAFT_VERSION/builds/$PAPER_BUILD/downloads/paper-$MINECRAFT_VERSION-$PAPER_BUILD.jar"

    temporary_file="$SERVER_DIR/server.jar.tmp"

    rm -f "$temporary_file"

    download_file \
        "$download_url" \
        "$temporary_file"

    mv "$temporary_file" "$SERVER_JAR"

    chmod +x "$SERVER_JAR"
}

show_summary() {
    print_header "Installation complete"

    echo "Minecraft version : $MINECRAFT_VERSION"
    echo "Paper build       : $PAPER_BUILD"
    echo "Server directory  : $SERVER_DIR"
    echo "Initial RAM       : $INITIAL_RAM"
    echo "Maximum RAM       : $MAX_RAM"
    echo "Server port       : $SERVER_PORT"
    echo "Automatic restart : $AUTO_RESTART"

    echo

    echo "Commands:"
    echo

    echo "Start:"
    echo "  cd \"$SERVER_DIR\""
    echo "  ./start.sh"

    echo

    echo "Stop:"
    echo "  ./stop.sh"

    echo

    echo "Restart:"
    echo "  ./restart.sh"

    echo

    echo "Console:"
    echo "  ./console.sh"

    echo

    echo "Status:"
    echo "  ./status.sh"

    echo

    echo "Server installed successfully!"
}

main() {
    print_header "Minecraft Paper Server Installer"

    echo "Linux Edition"
    echo "Version: $SCRIPT_VERSION"
    echo

    echo "Current user: $CURRENT_USER"
    echo "Home directory: $HOME_DIR"

    if ! command_exists curl; then
        print_header "Installing curl"

        install_package curl
    fi

    if ! command_exists python3; then
        print_header "Installing Python"

        install_package python3
    fi

    choose_server_directory

    check_java

    check_screen

    choose_paper_version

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
