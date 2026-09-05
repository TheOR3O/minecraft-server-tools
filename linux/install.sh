#!/usr/bin/env bash

set -euo pipefail

PAPER_API="https://fill.papermc.io/v3"

SCRIPT_VERSION="1.1.0"

CURL_OPTIONS=(
    --fail
    --silent
    --show-error
    --location
    --proto '=https'
    --tlsv1.2
    --retry 3
    --retry-delay 2
    --connect-timeout 10
)

CURRENT_USER="$(id -un)"
HOME_DIR="${HOME:?HOME must be set}"

SERVER_DIR=""
SERVER_JAR=""
MINECRAFT_VERSION=""
PAPER_BUILD=""
PAPER_DOWNLOAD_URL=""
PAPER_CHECKSUM=""
MAX_RAM=""
INITIAL_RAM=""
SERVER_PORT="25565"

AUTO_RESTART="true"
NO_GUI="true"

PACKAGE_MANAGER=""

run_privileged() {
    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        "$@"
    elif command_exists sudo; then
        sudo "$@"
    else
        print_error "sudo is required when the installer is not run as root."
        exit 1
    fi
}

print_header() {
    printf '\n%s\n\n' "$1"
}

print_error() {
    printf '\nError: %s\n' "$1" >&2
}

pause() {
    read -r -p "Press Enter to continue..." < /dev/tty
}

read_input() {
    local prompt="$1"
    local __result_variable="$2"
    local result

    if [[ ! -r /dev/tty ]]; then
        print_error "Interactive input requires a terminal. Run this script from a terminal."
        exit 1
    fi

    read -r -p "$prompt" result < /dev/tty
    printf -v "$__result_variable" '%s' "$result"
}

ask_yes_no() {
    local question="$1"
    local default="$2"
    local answer

    while true; do
        if [[ "$default" == "true" ]]; then
            read_input "$question [Y/n] " answer
            answer="${answer:-y}"
        else
            read_input "$question [y/N] " answer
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
            run_privileged apt-get update
            run_privileged apt-get install -y "$package"
            ;;
        dnf)
            run_privileged dnf install -y "$package"
            ;;
        yum)
            run_privileged yum install -y "$package"
            ;;
        pacman)
            run_privileged pacman -Sy --noconfirm "$package"
            ;;
        zypper)
            run_privileged zypper --non-interactive install "$package"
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
            run_privileged apt-get update
            run_privileged apt-get install -y openjdk-21-jre-headless
            ;;
        dnf)
            run_privileged dnf install -y java-21-openjdk-headless
            ;;
        yum)
            run_privileged yum install -y java-21-openjdk-headless
            ;;
        pacman)
            run_privileged pacman -Sy --noconfirm jre21-openjdk
            ;;
        zypper)
            run_privileged zypper --non-interactive install java-21-openjdk-headless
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

install_required_tools() {
    local missing=()

    command_exists curl || missing+=(curl)
    command_exists python3 || missing+=(python3)
    command_exists screen || missing+=(screen)

    if ! command_exists sha256sum && ! command_exists shasum; then
        missing+=(coreutils)
    fi

    if [[ "${#missing[@]}" -eq 0 ]]; then
        return
    fi

    print_header "Installing required tools"
    echo "Installing: ${missing[*]}"

    for package in "${missing[@]}"; do
        install_package "$package"
    done
}

get_json() {
    local url="$1"

    curl "${CURL_OPTIONS[@]}" "$url"
}

download_file() {
    local url="$1"
    local destination="$2"

    echo
    echo "Downloading:"
    echo "$url"
    echo

    curl "${CURL_OPTIONS[@]}" \
        --progress-bar \
        --output "$destination" \
        "$url"

    if [[ ! -s "$destination" ]]; then
        print_error "The downloaded file is empty."
        return 1
    fi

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
    local megabytes

    if [[ "$ram" =~ ^[0-9]+[Gg]$ ]]; then
        return 0
    fi

    if [[ "$ram" =~ ^[0-9]+[Mm]$ ]]; then
        megabytes="${ram%[Mm]}"
        (( 10#$megabytes >= 512 )) && return 0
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

    read_input "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            SERVER_DIR="$HOME_DIR/minecraft"
            ;;
        2)
            SERVER_DIR="$HOME_DIR/Minecraft"
            ;;
        3)
            read_input "Enter server directory: " SERVER_DIR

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

    local versions_text

    versions_text="$(
        printf '%s' "$versions_json" |
        python3 -c '
import json
import re
import sys

data = json.load(sys.stdin)
versions = [
    version
    for group in data.get("versions", {}).values()
    for version in group
    if re.fullmatch(r"[0-9]+(?:\.[0-9]+)+", version)
]

def version_key(version):
    return tuple(int(part) for part in version.split("."))

for version in sorted(set(versions), key=version_key, reverse=True):
    print(version)
'
    )"

    if [[ -z "$versions_text" ]]; then
        print_error "No Paper versions were returned."
        exit 1
    fi

    mapfile -t versions <<< "$versions_text"

    echo
    echo "  1) Latest Minecraft version"
    echo "  2) Choose a Minecraft version"
    echo "  3) Enter version manually"
    echo

    local choice

    read_input "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            MINECRAFT_VERSION="${versions[0]}"
            ;;
        2)
            echo
            echo "Recent Paper versions:"
            echo

            local display_number=1
            local i

            for ((i=0; i<${#versions[@]} && i<30; i++)); do
                printf "  %2d) %s\n" "$display_number" "${versions[$i]}"
                ((display_number += 1))
            done

            echo

            local selected

            read_input "Enter version number: " selected

            if ! [[ "$selected" =~ ^[0-9]+$ ]]; then
                print_error "Invalid version number."
                exit 1
            fi

            local index=$((selected - 1))

            if (( index < 0 || index >= ${#versions[@]} || index >= 30 )); then
                print_error "Invalid version number."
                exit 1
            fi

            MINECRAFT_VERSION="${versions[$index]}"
            ;;
        3)
            read_input "Enter Minecraft version: " MINECRAFT_VERSION

            if ! [[ "$MINECRAFT_VERSION" =~ ^[0-9]+(\.[0-9]+){1,2}(-[A-Za-z0-9.-]+)?$ ]]; then
                print_error "Invalid Minecraft version."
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
        "$PAPER_API/projects/paper/versions/$MINECRAFT_VERSION/builds"
    )"

    local build_records_text

    build_records_text="$(
        printf '%s' "$builds_json" |
        python3 -c '
import json
import sys

for build in json.load(sys.stdin):
    download = build.get("downloads", {}).get("server:default", {})
    url = download.get("url")
    checksum = download.get("checksums", {}).get("sha256")
    if url and checksum:
        print(str(build["id"]) + "\t" + url + "\t" + checksum)
'
    )"

    mapfile -t build_records <<< "$build_records_text"

    if [[ -z "$build_records_text" ]]; then
        print_error "No Paper builds were found for $MINECRAFT_VERSION."
        exit 1
    fi

    echo
    echo "  1) Latest build"
    echo "  2) Choose a build"
    echo

    local choice

    read_input "Choose [1]: " choice
    choice="${choice:-1}"

    case "$choice" in
        1)
            PAPER_BUILD="${build_records[0]%%$'\t'*}"
            ;;
        2)
            echo
            echo "Recent builds:"
            echo

            local start=0

            if (( ${#build_records[@]} > 20 )); then
                start=$((${#build_records[@]} - 20))
            fi

            local i

            for ((i=start; i<${#build_records[@]}; i++)); do
                echo "  ${build_records[$i]%%$'\t'*}"
            done

            echo

            read_input "Enter build number: " PAPER_BUILD

            if ! [[ "$PAPER_BUILD" =~ ^[0-9]+$ ]]; then
                print_error "Invalid build number."
                exit 1
            fi

            local found=false

            for record in "${build_records[@]}"; do
                if [[ "${record%%$'\t'*}" == "$PAPER_BUILD" ]]; then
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

    for record in "${build_records[@]}"; do
        if [[ "${record%%$'\t'*}" == "$PAPER_BUILD" ]]; then
            record="${record#*$'\t'}"
            PAPER_DOWNLOAD_URL="${record%%$'\t'*}"
            PAPER_CHECKSUM="${record#*$'\t'}"
            break
        fi
    done

    if [[ -z "$PAPER_DOWNLOAD_URL" ]]; then
        print_error "No download URL was returned for Paper build $PAPER_BUILD."
        exit 1
    fi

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

    read_input "Maximum RAM [2]: " choice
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
            read_input "Maximum RAM (example: 8G or 8192M): " MAX_RAM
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

    MAX_RAM="${MAX_RAM^^}"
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
        read_input "Minecraft port [25565]: " SERVER_PORT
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

    read_input "Server MOTD [A Minecraft Server]: " motd
    motd="${motd:-A Minecraft Server}"

    read_input "Maximum players [20]: " max_players
    max_players="${max_players:-20}"

    read_input "Difficulty [easy]: " difficulty
    difficulty="${difficulty:-easy}"

    read_input "Gamemode [survival]: " gamemode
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

    read_input "View distance [10]: " view_distance
    view_distance="${view_distance:-10}"

    read_input "Simulation distance [10]: " simulation_distance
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

    cat > "$SERVER_DIR/.mc-tools.conf" <<EOF
initial_ram=$INITIAL_RAM
maximum_ram=$MAX_RAM
auto_restart=$AUTO_RESTART
EOF

    cat > "$SERVER_DIR/configure.sh" <<'EOF'
#!/usr/bin/env bash

    set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PROPERTIES="$SCRIPT_DIR/server.properties"
CONFIG="$SCRIPT_DIR/.mc-tools.conf"

read_input() {
    local prompt="$1"
    local __result_variable="$2"
    local result

    read -r -p "$prompt" result < /dev/tty
    printf -v "$__result_variable" '%s' "$result"
}

set_property() {
    local key="$1"
    local value="$2"
    local temporary_file

    temporary_file="$(mktemp)"
    awk -v key="$key" -v value="$value" '
        BEGIN { replaced = 0 }
        index($0, key "=") == 1 {
            if (!replaced) {
                print key "=" value
                replaced = 1
            }
            next
        }
        { print }
        END {
            if (!replaced) print key "=" value
        }
    ' "$PROPERTIES" > "$temporary_file"
    mv "$temporary_file" "$PROPERTIES"
}

get_property() {
    local key="$1"
    local default="$2"
    local value

    value="$(awk -F= -v key="$key" '$1 == key { value = substr($0, length(key) + 2) } END { print value }' "$PROPERTIES" 2>/dev/null || true)"
    printf '%s' "${value:-$default}"
}

set_config() {
    local key="$1"
    local value="$2"
    local temporary_file

    temporary_file="$(mktemp)"
    awk -v key="$key" -v value="$value" '
        BEGIN { replaced = 0 }
        index($0, key "=") == 1 {
            if (!replaced) {
                print key "=" value
                replaced = 1
            }
            next
        }
        { print }
        END {
            if (!replaced) print key "=" value
        }
    ' "$CONFIG" > "$temporary_file"
    mv "$temporary_file" "$CONFIG"
}

get_config() {
    local key="$1"
    local default="$2"
    local value

    value="$(awk -F= -v key="$key" '$1 == key { value = substr($0, length(key) + 2) } END { print value }' "$CONFIG" 2>/dev/null || true)"
    printf '%s' "${value:-$default}"
}

yes_no() {
    local question="$1"
    local current="$2"
    local answer

    if [[ "$current" == "true" ]]; then
        read_input "$question [Y/n]: " answer
        answer="${answer:-y}"
    else
        read_input "$question [y/N]: " answer
        answer="${answer:-n}"
    fi

    [[ "${answer,,}" == "y" || "${answer,,}" == "yes" ]]
}

choose_gamemode() {
    echo; echo "Gamemode"; echo "  1) Survival"; echo "  2) Creative"; echo "  3) Adventure"; echo "  4) Spectator"
    echo "Current: $1"
    local choice
    read_input "Choose [keep current]: " choice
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
    echo; echo "Difficulty"; echo "  1) Peaceful"; echo "  2) Easy"; echo "  3) Normal"; echo "  4) Hard"
    echo "Current: $1"
    local choice
    read_input "Choose [keep current]: " choice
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
    local choice

    echo; echo "$name"; echo "  1) 6"; echo "  2) 8"; echo "  3) 10"; echo "  4) 12"; echo "  5) 16"; echo "  6) Custom"
    echo "Current: $current"
    read_input "Choose [keep current]: " choice
    case "$choice" in
        1) set_property "$key" 6 ;;
        2) set_property "$key" 8 ;;
        3) set_property "$key" 10 ;;
        4) set_property "$key" 12 ;;
        5) set_property "$key" 16 ;;
        6)
            local custom
            read_input "Enter distance: " custom
            [[ "$custom" =~ ^[0-9]+$ ]] && set_property "$key" "$custom" || echo "Invalid distance."
            ;;
        "") ;;
        *) echo "Invalid choice." ;;
    esac
}

configure_ram() {
    local current_max current_initial new_max new_initial
    current_max="$(get_config maximum_ram 2G)"
    current_initial="$(get_config initial_ram 1G)"
    echo; echo "Current initial RAM: $current_initial"; echo "Current maximum RAM: $current_max"
    read_input "Maximum RAM in GB [keep current]: " new_max
    [[ -z "$new_max" ]] && return
    if [[ ! "$new_max" =~ ^[0-9]+$ ]] || (( new_max < 1 )); then
        echo "Invalid RAM."
        return
    fi
    new_initial=$((new_max / 2))
    (( new_initial < 1 )) && new_initial=1
    set_config maximum_ram "${new_max}G"
    set_config initial_ram "${new_initial}G"
}

configure_server() {
    while true; do
        echo; echo "Minecraft Server Configuration"
        echo "  1) MOTD"; echo "  2) Gamemode"; echo "  3) Difficulty"; echo "  4) Max players"
        echo "  5) View distance"; echo "  6) Simulation distance"; echo "  7) Server port"
        echo "  8) PvP"; echo "  9) Command blocks"; echo " 10) Whitelist"; echo " 11) Online mode"
        echo " 12) Hardcore"; echo " 13) Force gamemode"; echo " 14) Allow flight"; echo " 15) Spawn protection"
        echo " 16) Nether"; echo " 17) Animals"; echo " 18) Monsters"; echo " 19) NPCs"; echo " 20) RAM"
        echo " 21) Auto restart"; echo " 22) Save and exit"
        local choice
        read_input "Choose [22]: " choice
        choice="${choice:-22}"
        case "$choice" in
            1) local value; read_input "MOTD [$(get_property motd 'A Minecraft Server')]: " value; [[ -n "$value" ]] && set_property motd "$value" ;;
            2) choose_gamemode "$(get_property gamemode survival)" ;;
            3) choose_difficulty "$(get_property difficulty easy)" ;;
            4) local players; read_input "Maximum players [$(get_property max-players 20)]: " players; if [[ -z "$players" || "$players" =~ ^[0-9]+$ ]] && [[ -z "$players" || "$players" -ge 1 ]]; then [[ -n "$players" ]] && set_property max-players "$players"; else echo "Invalid player count."; fi ;;
            5) choose_distance view-distance "View distance" "$(get_property view-distance 10)" ;;
            6) choose_distance simulation-distance "Simulation distance" "$(get_property simulation-distance 10)" ;;
            7)
                local port
                read_input "Server port [$(get_property server-port 25565)]: " port
                if [[ -z "$port" ]]; then
                    :
                elif [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 )); then
                    set_property server-port "$port"
                else
                    echo "Invalid port."
                fi
                ;;
            8|9|10|11|12|13|14|16|17|18|19)
                local key label default
                case "$choice" in
                    8) key=pvp; label="Enable PvP?"; default=true;; 9) key=enable-command-block; label="Enable command blocks?"; default=false;;
                    10) key=white-list; label="Enable whitelist?"; default=false;; 11) key=online-mode; label="Enable online mode?"; default=true;;
                    12) key=hardcore; label="Enable hardcore?"; default=false;; 13) key=force-gamemode; label="Force gamemode?"; default=false;;
                    14) key=allow-flight; label="Allow flight?"; default=false;; 16) key=allow-nether; label="Enable Nether?"; default=true;;
                    17) key=spawn-animals; label="Spawn animals?"; default=true;; 18) key=spawn-monsters; label="Spawn monsters?"; default=true;; 19) key=spawn-npcs; label="Spawn NPCs?"; default=true;;
                esac
                if yes_no "$label" "$(get_property "$key" "$default")"; then set_property "$key" true; else set_property "$key" false; fi ;;
            15)
                local protection
                read_input "Spawn protection [$(get_property spawn-protection 16)]: " protection
                if [[ -z "$protection" ]]; then
                    :
                elif [[ "$protection" =~ ^[0-9]+$ ]]; then
                    set_property spawn-protection "$protection"
                else
                    echo "Invalid value."
                fi
                ;;
            20) configure_ram ;;
            21) if yes_no "Enable automatic crash restart?" "$(get_config auto_restart true)"; then set_config auto_restart true; else set_config auto_restart false; fi ;;
            22) echo "Configuration saved. Restart the server for changes to take effect."; return ;;
            *) echo "Invalid choice." ;;
        esac
    done
}

configure_server
EOF

    cat > "$SERVER_DIR/start.sh" <<EOF
#!/usr/bin/env bash

set -Euo pipefail

SCRIPT_DIR="\$(cd -- "\$(dirname -- "\${BASH_SOURCE[0]}")" && pwd)"
SERVER_DIR="\$SCRIPT_DIR"
SCREEN_NAME="minecraft"
CONFIG="\$SERVER_DIR/.mc-tools.conf"

read_config() {
    local key="\$1"
    local default="\$2"

    local value

    value="\$(awk -F= -v key="\$key" \
        '\$1 == key { value = substr(\$0, length(key) + 2) } END { print value }' \
        "\$CONFIG" 2>/dev/null || true)"
    printf '%s\\n' "\${value:-\$default}"
}

initial_ram="\$(read_config initial_ram 1G)"
maximum_ram="\$(read_config maximum_ram 2G)"
auto_restart="\$(read_config auto_restart true)"

if ! [[ "\$initial_ram" =~ ^[1-9][0-9]*[MG]$ ]] ||
   ! [[ "\$maximum_ram" =~ ^[1-9][0-9]*[MG]$ ]] ||
   ! [[ "\$auto_restart" == true || "\$auto_restart" == false ]]; then
    echo "Invalid values in .mc-tools.conf. Run ./configure.sh."
    exit 1
fi

export initial_ram maximum_ram auto_restart

if screen -list | grep -q "\\.\${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is already running."
    exit 0
fi

cd "\$SERVER_DIR" || exit 1

if ! screen -dmS "\$SCREEN_NAME" bash -c '
while true; do
    if java -Xms\${initial_ram} -Xmx\${maximum_ram} -jar server.jar --nogui; then
        EXIT_CODE=0
    else
        EXIT_CODE=\$?
    fi

    echo
    echo "Minecraft server exited with code \$EXIT_CODE."

    if [ "\${auto_restart}" != "true" ]; then
        break
    fi

    echo "Restarting in 5 seconds..."
    sleep 5
done
'; then
    echo "Could not create the screen session. Is screen installed?" >&2
    exit 1
fi

echo "Minecraft server started."
echo "Use ./console.sh to open the console."
EOF

    cat > "$SERVER_DIR/stop.sh" <<EOF
#!/usr/bin/env bash

set -Eeuo pipefail

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\\.\${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 0
fi

screen -S "\$SCREEN_NAME" -X stuff "stop\$(printf '\\r')"

echo "Stop command sent."

for i in {1..60}; do
    if ! screen -list | grep -q "\\.\${SCREEN_NAME}[[:space:]]"; then
        echo "Minecraft server stopped."
        exit 0
    fi

    sleep 1
done

echo "Server did not stop within 60 seconds."
exit 1
EOF

    cat > "$SERVER_DIR/plugin.sh" <<'EOF'
#!/usr/bin/env bash

set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_DIR="$SCRIPT_DIR/plugins"

curl_options=(
    --fail
    --silent
    --show-error
    --location
    --proto '=https'
    --tlsv1.2
    --retry 3
    --retry-delay 2
    --connect-timeout 10
)

download_plugin() {
    local url="$1"
    local filename
    local temporary_file

    if [[ ! "$url" =~ ^https://[^[:space:]]+$ ]]; then
        echo "Invalid plugin URL. Only HTTPS URLs are accepted." >&2
        return 1
    fi

    filename="${url##*/}"
    filename="${filename%%\?*}"

    if [[ ! "$filename" =~ ^[A-Za-z0-9._-]+\.jar$ ]]; then
        echo "Plugin URL must point to a .jar file: $url" >&2
        return 1
    fi

    mkdir -p "$PLUGIN_DIR"
    temporary_file="$(mktemp "$PLUGIN_DIR/.${filename}.XXXXXX")"

    echo "Downloading $filename..."
    rm -f "$temporary_file"
    curl "${curl_options[@]}" --output "$temporary_file" "$url"

    if [[ ! -s "$temporary_file" ]]; then
        rm -f "$temporary_file"
        echo "Downloaded plugin is empty: $filename" >&2
        return 1
    fi

    mv -f "$temporary_file" "$PLUGIN_DIR/$filename"
    echo "Installed: $PLUGIN_DIR/$filename"
}

if screen -list 2>/dev/null | grep -q '\.minecraft[[:space:]]'; then
    echo "Stop the Minecraft server before installing plugins." >&2
    exit 1
fi

if (( $# > 0 )); then
    for url in "$@"; do
        download_plugin "$url"
    done
else
    echo "Paste an HTTPS plugin .jar URL, or press Enter to finish."
    while true; do
        read -r -p "Plugin URL: " url < /dev/tty
        [[ -z "$url" ]] && break
        download_plugin "$url"
    done
fi
EOF

    cat > "$SERVER_DIR/restart.sh" <<EOF
#!/usr/bin/env bash

set -Eeuo pipefail

    SCRIPT_DIR="\$(cd -- "\$(dirname -- "\${BASH_SOURCE[0]}")" && pwd)"

    if ! "\$SCRIPT_DIR/stop.sh"; then
    echo "Restart cancelled because the server did not stop cleanly."
    exit 1
fi

sleep 2

    "\$SCRIPT_DIR/start.sh"
EOF

    cat > "$SERVER_DIR/console.sh" <<EOF
#!/usr/bin/env bash

set -Eeuo pipefail

SCREEN_NAME="minecraft"

if ! screen -list | grep -q "\\.\${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server is not running."
    exit 1
fi

screen -D -r "\$SCREEN_NAME"
EOF

    cat > "$SERVER_DIR/status.sh" <<EOF
#!/usr/bin/env bash

set -Eeuo pipefail

SCREEN_NAME="minecraft"

if screen -list | grep -q "\\.\${SCREEN_NAME}[[:space:]]"; then
    echo "Minecraft server: RUNNING"
    screen -list | grep "\\.\${SCREEN_NAME}[[:space:]]"
else
    echo "Minecraft server: STOPPED"
fi
EOF

    chmod +x \
        "$SERVER_DIR/start.sh" \
        "$SERVER_DIR/stop.sh" \
        "$SERVER_DIR/restart.sh" \
        "$SERVER_DIR/console.sh" \
        "$SERVER_DIR/status.sh" \
        "$SERVER_DIR/plugin.sh" \
        "$SERVER_DIR/configure.sh"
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

configure.sh
    Interactively customize server properties, RAM, port, and restart behavior.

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

plugin.sh
    Install HTTPS plugin JAR links into plugins/.

Plugin example:
    ./plugin.sh https://example.com/plugin.jar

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

    local temporary_file
    local actual_checksum

    temporary_file="$SERVER_DIR/.server.jar.tmp.$$"

    rm -f "$temporary_file"

    download_file \
        "$PAPER_DOWNLOAD_URL" \
        "$temporary_file"

    if command_exists sha256sum; then
        actual_checksum="$(sha256sum "$temporary_file" | awk '{print $1}')"
    elif command_exists shasum; then
        actual_checksum="$(shasum -a 256 "$temporary_file" | awk '{print $1}')"
    else
        rm -f "$temporary_file"
        print_error "No SHA-256 checksum utility is available."
        exit 1
    fi

    if [[ "$actual_checksum" != "$PAPER_CHECKSUM" ]]; then
        rm -f "$temporary_file"
        print_error "Paper download checksum verification failed."
        exit 1
    fi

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

    if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
        echo "Warning: running as root is not recommended."
        echo
    fi

    echo "Current user: $CURRENT_USER"
    echo "Home directory: $HOME_DIR"

    install_required_tools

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
