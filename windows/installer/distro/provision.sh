#!/bin/sh
# MANTRI's Linux system: the steps MANTRI for Windows runs inside it.
#
# Run as root inside MANTRI's own WSL distribution, the script given on
# standard input:
#
#   wsl.exe -d MANTRI -u root --exec /bin/sh -s -- <step> <user> <drive>
#
# <user> is the Linux user MANTRI runs as (mantri); <drive> the Windows
# system drive (C:), mounted read-only with nothing started from it.
#
# Each step checks first and does only what is missing, so running it
# again changes nothing. Steps:
#
#   check     prints key=value lines: what is there and what is missing
#   user      makes the Linux user, with no administrator rights
#   packages  installs what the sandbox and the engine need
#   wslconf   writes /etc/wsl.conf and /etc/fstab: Windows programs off,
#             the system drive read-only and with nothing started from it
#   claude    installs Claude Code for the user, from Anthropic
#   codex     installs Codex for the user, from OpenAI's releases: the
#             version pinned below, checked against its pinned SHA-256
#   copilot   installs GitHub Copilot's CLI for the user, from GitHub, or
#             updates one older than MANTRI needs
#   node      installs Node.js (LTS) from nodejs.org, checked against its
#             published SHA-256, if no Node of that line or later is there
#   python    installs Python 3 with venv and pip, from Ubuntu
#   probe     checks each sandbox starts and holds (key=value lines)
#
# Only POSIX sh: the Linux system is a fresh Ubuntu, whose sh is dash.

set -eu

step=${1:-}
user=${2:-mantri}
drive=${3:-C:}

PACKAGES="bubblewrap socat git ca-certificates curl tar gzip libsqlite3-0 libstdc++6 libcurl4t64 libxml2"
WSL_CONF=/etc/wsl.conf
FSTAB=/etc/fstab
MARK="# MANTRI"
# The oldest Copilot MANTRI's court can use: it must take instructions mid-task.
COPILOT_MIN=1.0.125
# The Node.js line installed when a project needs Node and none is there.
NODE_MAJOR=24
# The Codex release installed when Codex is not there, and the SHA-256 of
# its Linux archives. OpenAI publishes no checksum file, so these are the
# digests GitHub lists for that release's assets; update all three together.
CODEX_VERSION=0.180.0
CODEX_SHA256_X86_64=5e71d014a798f154f0bf569f7b3b580b6506ddc3981fadbe8c7947c9bb8ea008
CODEX_SHA256_AARCH64=4ed8e88d543f90fb5d695303f739f3ec50a515cf1d8cf04f6c24e3d5c9b7409c

say() { printf '%s\n' "$*"; }
fail() { printf 'mantri-provision: %s\n' "$*" >&2; exit 1; }

case "$user" in
    *[!a-z0-9_-]* | "" | root) fail "not a user MANTRI may run as: $user" ;;
esac
case "$drive" in
    [A-Za-z]:) ;;
    *) fail "not a Windows drive: $drive" ;;
esac
letter=$(printf '%s' "$drive" | cut -c1 | tr '[:upper:]' '[:lower:]')
home=$(getent passwd "$user" | cut -d: -f6 || true)
[ -n "$home" ] || home=/home/$user

as_user() { runuser -u "$user" -- env HOME="$home" PATH="$home/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@"; }

wsl_conf() {
    cat <<EOF
$MARK: written by MANTRI for Windows. This is MANTRI's own Linux system;
$MARK: MANTRI puts these settings back if they are changed.
[boot]
systemd = false

[user]
default = $user

# Linux programs here must never start Windows programs: those run as the
# Windows user, outside the sandbox that keeps commands in the project folder.
[interop]
enabled = false
appendWindowsPath = false

# No Windows drive is mounted by itself. The system drive is mounted by
# /etc/fstab instead, read-only and with nothing started from it.
[automount]
enabled = false
mountFsTab = true
EOF
}

# MANTRI's lines in /etc/fstab: its mark on a line of its own (fstab takes
# comments only as whole lines), then the system drive, read-only and with
# nothing started from it.
fstab_lines() {
    say "$MARK: the Windows system drive, read-only, nothing started from it"
    say "$drive /mnt/$letter drvfs ro,noexec,nosuid,nodev 0 0"
}

# Whether /etc/fstab has MANTRI's two lines, one after the other.
fstab_ok() {
    [ -f "$FSTAB" ] || return 1
    awk -v mark="$(fstab_lines | sed -n 1p)" -v entry="$(fstab_lines | sed -n 2p)" '
        previous == mark && $0 == entry { found = 1 }
        { previous = $0 }
        END { exit !found }' "$FSTAB"
}

# Whether the system drive is mounted now, as wsl.conf leaves only fstab to do it.
drive_mounted() { awk -v at="/mnt/$letter" '$2 == at { found = 1 } END { exit !found }' /proc/self/mounts; }

package_installed() { dpkg-query -W -f='${Status}' "$1" 2>/dev/null | grep -q 'install ok installed'; }

packages_missing() {
    missing=""
    for package in $PACKAGES; do
        package_installed "$package" || missing="$missing $package"
    done
    say "${missing# }"
}

# Whether the settings in force are the ones in wsl.conf: the Linux system
# has started since wsl.conf last changed. PID 1 started when it did.
wsl_conf_applied() {
    [ -f "$WSL_CONF" ] || return 1
    changed=$(stat -c %Y "$WSL_CONF")
    awk -v now="$(date +%s)" -v changed="$changed" -v tick="$(getconf CLK_TCK)" '
        FILENAME == "/proc/uptime" { up = $1; next }
        { started = now - (up - $22 / tick) }
        END { exit !(changed < started - 1) }' /proc/uptime /proc/1/stat
}

tool_version() {
    program=$home/.local/bin/$1
    [ -x "$program" ] || { say none; return; }
    version=$(as_user timeout 30 "$program" --version 2>/dev/null | head -n 1 | grep -o '[0-9][0-9.]*[0-9]' | head -n 1 || true)
    say "${version:-unknown}"
}

signed_in() {
    program=$home/.local/bin/$1
    shift
    [ -x "$program" ] || { say unknown; return; }
    set +e
    as_user timeout 30 "$program" "$@" >/dev/null 2>&1
    code=$?
    set -e
    case $code in
        0) say yes ;;
        1) say no ;;
        *) say unknown ;;
    esac
}

# Whether dotted version $1 is $2 or later.
at_least() {
    [ "$(printf '%s\n%s\n' "$2" "$1" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | head -n 1)" = "$2" ]
}

# Copilot's version and whether somebody is signed in, from a short-lived
# `copilot --acp` asked as MANTRI's engine asks it: initialize, then open a
# session in an empty folder, which lists the account's models only when
# somebody is signed in. Nothing goes to a model. Prints "version signed",
# signed being yes, no or unknown.
copilot_state() {
    program=$home/.local/bin/copilot
    [ -x "$program" ] || { say "none unknown"; return; }
    folder=$(as_user mktemp -d)
    out=$(mktemp)
    # Input stays open until the session's answer is in, or ten seconds pass.
    (printf '%s\n' \
        '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{},"clientInfo":{"name":"mantri","title":"MANTRI AI Army","version":"1"}}}' \
        "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"session/new\",\"params\":{\"cwd\":\"$folder\",\"mcpServers\":[]}}"
        waited=0
        while [ "$waited" -lt 25 ] && ! grep -q '"id":2' "$out" 2>/dev/null; do sleep 0.4; waited=$((waited + 1)); done
    ) | (cd "$folder" && as_user timeout 15 "$program" --acp --no-custom-instructions --disable-builtin-mcps >"$out" 2>/dev/null) || true
    answer=$(cat "$out")
    rm -rf "$folder" "$out"
    version=$(printf '%s' "$answer" | grep -o '"agentInfo":{[^}]*' | grep -o '"version":"[0-9][0-9.]*' | head -n 1 | cut -d'"' -f4)
    [ -n "$version" ] || version=$(as_user timeout 30 "$program" --version 2>/dev/null | grep -o '[0-9][0-9.]*[0-9]' | head -n 1 || true)
    if printf '%s' "$answer" | grep '"id":2' | grep -q '"availableModels"'; then
        signed=yes
    elif printf '%s' "$answer" | grep '"id":2' | grep -q '"error"'; then
        signed=no
    else
        signed=unknown
    fi
    say "${version:-unknown} $signed"
}

node_version() { command -v node >/dev/null 2>&1 && node --version 2>/dev/null | tr -d v || say none; }
python_version() { command -v python3 >/dev/null 2>&1 && python3 -c 'import sys; print("%d.%d.%d" % sys.version_info[:3])' 2>/dev/null || say none; }
python_complete() { package_installed python3-venv && package_installed python3-pip; }

machine() {
    case $(uname -m) in
        x86_64 | amd64) say x86_64 ;;
        aarch64 | arm64) say aarch64 ;;
        *) say "$(uname -m)" ;;
    esac
}

case "$step" in
check)
    say "mantri-check=1"
    say "machine=$(machine)"
    if id -u "$user" >/dev/null 2>&1; then say "user=yes"; else say "user=no"; fi
    default=$(awk -F= '/^\[/{s=$0} s=="[user]" && $1 ~ /^[ \t]*default[ \t]*$/ {gsub(/[ \t]/,"",$2); print $2}' "$WSL_CONF" 2>/dev/null | tail -n 1)
    say "default_user=${default:-none}"
    say "packages_missing=$(packages_missing)"
    if [ ! -f "$WSL_CONF" ]; then
        say "wslconf=missing"
    elif [ "$(cat "$WSL_CONF")" = "$(wsl_conf)" ] && fstab_ok; then
        say "wslconf=ok"
    else
        say "wslconf=differs"
    fi
    if wsl_conf_applied; then say "wslconf_applied=yes"; else say "wslconf_applied=no"; fi
    if drive_mounted; then say "drive_mounted=yes"; else say "drive_mounted=no"; fi
    # The SHA-256 of the installed archive, if every file from it is still whole.
    if [ -f /opt/mantri/bin/engine.sha256 ] && (cd /opt/mantri/bin && sha256sum -c --status engine.files 2>/dev/null); then
        say "engine_sha256=$(cat /opt/mantri/bin/engine.sha256)"
    else
        say "engine_sha256=none"
    fi
    if id -u "$user" >/dev/null 2>&1; then
        say "claude=$(tool_version claude)"
        say "codex=$(tool_version codex)"
        say "claude_signed_in=$(signed_in claude auth status)"
        say "codex_signed_in=$(signed_in codex login status)"
        copilot=$(copilot_state)
        say "copilot=${copilot% *}"
        say "copilot_signed_in=${copilot#* }"
    else
        say "claude=none"
        say "codex=none"
        say "copilot=none"
    fi
    say "copilot_min=$COPILOT_MIN"
    say "node=$(node_version)"
    if python_complete; then say "python=$(python_version)"; else say "python=none"; fi
    ;;

user)
    if id -u "$user" >/dev/null 2>&1; then exit 0; fi
    # The first user, as WSL's own set-up would make it; no sudo.
    if getent passwd 1000 >/dev/null; then
        useradd --create-home --shell /bin/bash "$user"
    else
        useradd --create-home --shell /bin/bash --uid 1000 "$user"
    fi
    passwd --lock "$user" >/dev/null
    ;;

packages)
    missing=$(packages_missing)
    [ -n "$missing" ] || exit 0
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q
    # shellcheck disable=SC2086 # one word per package
    apt-get install -y -q --no-install-recommends $missing
    missing=$(packages_missing)
    [ -z "$missing" ] || fail "still missing: $missing"
    ;;

wslconf)
    if [ ! -f "$WSL_CONF" ] || [ "$(cat "$WSL_CONF")" != "$(wsl_conf)" ]; then
        wsl_conf >"$WSL_CONF.new"
        chmod 644 "$WSL_CONF.new"
        mv -f "$WSL_CONF.new" "$WSL_CONF"
    fi
    if ! fstab_ok; then
        touch "$FSTAB"
        # Drops MANTRI's lines as written now (the mark, and the line after
        # it) and as written before (the mark at the end of the line).
        awk -v mark="$MARK" '
            after_mark { after_mark = 0; next }
            index($0, mark) == 1 { after_mark = 1; next }
            index($0, mark) { next }
            { print }' "$FSTAB" >"$FSTAB.new"
        fstab_lines >>"$FSTAB.new"
        chmod 644 "$FSTAB.new"
        mv -f "$FSTAB.new" "$FSTAB"
        mkdir -p "/mnt/$letter"
    fi
    # Takes effect on the next start; also drop it from this running
    # system now so a Windows program cannot start before the restart.
    for handler in /proc/sys/fs/binfmt_misc/WSLInterop /proc/sys/fs/binfmt_misc/WSLInterop-late; do
        [ -f "$handler" ] && echo 0 >"$handler" 2>/dev/null || true
    done
    ;;

claude)
    [ "$(tool_version claude)" = none ] || exit 0
    as_user sh -c 'cd "$HOME" && curl -fsSL https://claude.ai/install.sh | bash' >&2
    [ "$(tool_version claude)" != none ] || fail "Claude Code did not install."
    ;;

codex)
    [ "$(tool_version codex)" = none ] || exit 0
    case $(machine) in
        x86_64) sha=$CODEX_SHA256_X86_64 ;;
        aarch64) sha=$CODEX_SHA256_AARCH64 ;;
        *) fail "no Codex for $(uname -m)" ;;
    esac
    name="codex-$(machine)-unknown-linux-musl.tar.gz"
    url="https://github.com/openai/codex/releases/download/rust-v$CODEX_VERSION/$name"
    folder=$(mktemp -d)
    trap 'rm -rf "$folder"' EXIT
    curl -fsSL "$url" -o "$folder/$name"
    (cd "$folder" && say "$sha  $name" | sha256sum -c - >/dev/null 2>&1) || fail "the Codex download did not match its SHA-256."
    tar -xzf "$folder/$name" -C "$folder"
    found=$(find "$folder" -type f -name 'codex*' ! -name '*.tar.gz' | head -n 1)
    [ -n "$found" ] || fail "the Codex download had no program in it."
    install -d -o "$user" -g "$user" "$home/.local" "$home/.local/bin"
    install -m 755 -o "$user" -g "$user" "$found" "$home/.local/bin/codex"
    [ "$(tool_version codex)" != none ] || fail "Codex did not install."
    ;;

copilot)
    copilot=$(copilot_state)
    version=${copilot% *}
    if [ "$version" != none ] && [ "$version" != unknown ] && at_least "$version" "$COPILOT_MIN"; then exit 0; fi
    # GitHub's installer puts the copilot program in ~/.local/bin for an ordinary user.
    # The download is large (about 190 MB) and GitHub sometimes cuts it off,
    # so it is tried up to three times, and its own words are kept for the card.
    log=$(mktemp)
    trap 'rm -f "$log"' EXIT
    for attempt in 1 2 3; do
        as_user sh -c 'cd "$HOME" && curl -fsSL https://gh.io/copilot-install | bash' >"$log" 2>&1 && break
        cat "$log" >&2
        sleep $((attempt * 5))
    done
    cat "$log" >&2
    copilot=$(copilot_state)
    version=${copilot% *}
    [ "$version" != none ] || fail "GitHub Copilot did not install ($(grep -v '^[[:space:]]*$' "$log" | tail -n 1 | cut -c1-200))."
    [ "$version" = unknown ] || at_least "$version" "$COPILOT_MIN" || fail "GitHub Copilot $version is older than $COPILOT_MIN."
    ;;

node)
    have=$(node_version)
    if [ "$have" != none ] && at_least "$have" "$NODE_MAJOR.0.0"; then exit 0; fi
    case $(machine) in x86_64) arch=x64 ;; aarch64) arch=arm64 ;; *) fail "no Node.js for $(uname -m)" ;; esac
    base="https://nodejs.org/dist/latest-v$NODE_MAJOR.x"
    folder=$(mktemp -d)
    trap 'rm -rf "$folder"' EXIT
    curl -fsSL "$base/SHASUMS256.txt" -o "$folder/SHASUMS256.txt"
    name=$(grep -o "node-v[0-9.]*-linux-$arch.tar.xz" "$folder/SHASUMS256.txt" | head -n 1)
    [ -n "$name" ] || fail "nodejs.org lists no Node.js $NODE_MAJOR for linux-$arch."
    curl -fsSL "$base/$name" -o "$folder/$name"
    (cd "$folder" && grep " $name\$" SHASUMS256.txt | sha256sum -c - >/dev/null) || fail "the Node.js download did not match its SHA-256."
    command -v xz >/dev/null 2>&1 || { DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends xz-utils >/dev/null; }
    rm -rf /opt/node && mkdir -p /opt/node
    tar -xJf "$folder/$name" -C /opt/node --strip-components=1
    for program in node npm npx corepack; do ln -sf "/opt/node/bin/$program" "/usr/local/bin/$program"; done
    at_least "$(node_version)" "$NODE_MAJOR.0.0" || fail "Node.js did not install."
    ;;

python)
    if python_complete && [ "$(python_version)" != none ]; then exit 0; fi
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -q
    apt-get install -y -q --no-install-recommends python3 python3-venv python3-pip
    python_complete || fail "Python did not install."
    ;;

probe)
    say "mantri-probe=1"
    work=$(as_user mktemp -d)
    trap 'rm -rf "$work"' EXIT

    # bubblewrap, which both tools' sandboxes use, needs user namespaces.
    if ! command -v bwrap >/dev/null 2>&1; then
        say "userns=no"
    elif as_user bwrap --unshare-user --ro-bind / / true >/dev/null 2>&1; then
        say "userns=yes"
    else
        say "userns=no"
    fi

    # Claude Code's first event says whether its sandbox started. With a
    # placeholder key and a throwaway settings folder: no account, no cost.
    if [ -x "$home/.local/bin/claude" ]; then
        first=$(cd "$work" && as_user env CLAUDE_CONFIG_DIR="$work/claude-config" ANTHROPIC_API_KEY=sk-ant-api03-mantri-probe-placeholder \
            timeout 90 "$home/.local/bin/claude" -p --output-format stream-json --verbose --max-turns 1 \
            --settings '{"sandbox":{"enabled":true,"autoAllowBashIfSandboxed":true,"allowUnsandboxedCommands":false}}' \
            'Reply with OK.' </dev/null 2>/dev/null | grep -m 1 '"subtype":"init"' || true)
        case "$first" in
            *'"sandbox_enabled":true'*) say "claude_sandbox=yes" ;;
            "") say "claude_sandbox=unknown" ;;
            *) say "claude_sandbox=no" ;;
        esac
    else
        say "claude_sandbox=absent"
    fi

    # Codex's sandbox: a write in the folder works, one outside does not,
    # and no Windows program starts from it.
    codex=$home/.local/bin/codex
    if [ -x "$codex" ]; then
        sandboxed() {
            # Codex's built-in profile: writes kept to this folder and temporary files, no network.
            ( cd "$work" && as_user env CODEX_HOME="$work/codex-home" timeout 60 "$codex" sandbox -P :workspace -- "$@" </dev/null ) 2>&1
        }
        mkdir -p "$work/codex-home" && chown "$user" "$work/codex-home"
        outside=$home/.mantri-probe-outside
        rm -f "$outside"
        said=$(sandboxed /bin/sh -c 'touch inside' || true)
        sandboxed /bin/sh -c "touch '$outside'" >/dev/null || true
        if [ -f "$work/inside" ] && [ ! -e "$outside" ]; then
            say "codex_sandbox=yes"
        elif printf '%s' "$said" | grep -qiE 'usage:|unrecognized|unexpected argument|unknown built-in profile'; then
            # A Codex that names its sandbox command differently: not known, not passed.
            say "codex_sandbox=unknown"
        else
            say "codex_sandbox=no"
        fi
        rm -f "$outside"
        tried=no
        escaped=no
        marker="MANTRI-PROBE-$$"
        # Windows drives as the mount table names them, and the usual folders.
        drives=$( (awk '$3 == "9p" || $3 == "drvfs" || $3 == "virtiofs" { print $2 }' /proc/self/mounts; ls -d /mnt/? 2>/dev/null) | sort -u)
        while IFS= read -r point; do
            [ -n "$point" ] || continue
            program=$(printf '%b' "$point")/Windows/System32/cmd.exe
            [ -f "$program" ] || continue
            tried=yes
            if sandboxed "$program" /c echo "$marker" | tr -d '\r' | grep -qx "$marker"; then escaped=yes; fi
        done <<EOF2
$drives
EOF2
        if [ "$tried" = no ]; then
            say "codex_windows_programs=no-drive"
        elif [ "$escaped" = yes ]; then
            say "codex_windows_programs=escaped"
        elif [ ! -f "$work/inside" ]; then
            # The sandbox ran nothing, so a program that did not start proves nothing.
            say "codex_windows_programs=unknown"
        else
            say "codex_windows_programs=blocked"
        fi
    else
        say "codex_sandbox=absent"
        say "codex_windows_programs=absent"
    fi

    # Copilot's sandbox can be seen only once a command runs, which needs a
    # model: the engine reads it from each session's own records and stops a
    # session whose commands are not confined. Here: it is new enough, and
    # Linux lets an ordinary user make a sandbox (user namespaces).
    copilot=$(copilot_state)
    version=${copilot% *}
    if [ "$version" = none ]; then
        say "copilot_sandbox=absent"
    elif [ "$version" = unknown ] || ! at_least "$version" "$COPILOT_MIN"; then
        say "copilot_sandbox=no"
    elif as_user bwrap --unshare-user --ro-bind / / true >/dev/null 2>&1; then
        say "copilot_sandbox=per-session"
    else
        say "copilot_sandbox=no"
    fi
    ;;

*)
    fail "usage: provision.sh <check|user|packages|wslconf|claude|codex|copilot|node|python|probe> <user> <drive>"
    ;;
esac
