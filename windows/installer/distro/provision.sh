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
#   codex     installs Codex for the user, from OpenAI's releases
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

fstab_line() { say "$drive /mnt/$letter drvfs ro,noexec,nosuid,nodev 0 0 $MARK"; }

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
    elif [ "$(cat "$WSL_CONF")" = "$(wsl_conf)" ] && grep -qxF "$(fstab_line)" "$FSTAB" 2>/dev/null; then
        say "wslconf=ok"
    else
        say "wslconf=differs"
    fi
    if wsl_conf_applied; then say "wslconf_applied=yes"; else say "wslconf_applied=no"; fi
    if [ -f /opt/mantri/bin/mantri-court ]; then
        say "engine_sha256=$(sha256sum /opt/mantri/bin/mantri-court | cut -d' ' -f1)"
    else
        say "engine_sha256=none"
    fi
    if id -u "$user" >/dev/null 2>&1; then
        say "claude=$(tool_version claude)"
        say "codex=$(tool_version codex)"
        say "claude_signed_in=$(signed_in claude auth status)"
        say "codex_signed_in=$(signed_in codex login status)"
    else
        say "claude=none"
        say "codex=none"
    fi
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
    if ! grep -qxF "$(fstab_line)" "$FSTAB" 2>/dev/null; then
        touch "$FSTAB"
        grep -vF "$MARK" "$FSTAB" >"$FSTAB.new" || true
        fstab_line >>"$FSTAB.new"
        chmod 644 "$FSTAB.new"
        mv -f "$FSTAB.new" "$FSTAB"
        mkdir -p "/mnt/$letter"
    fi
    ;;

claude)
    [ "$(tool_version claude)" = none ] || exit 0
    as_user sh -c 'cd "$HOME" && curl -fsSL https://claude.ai/install.sh | bash' >&2
    [ "$(tool_version claude)" != none ] || fail "Claude Code did not install."
    ;;

codex)
    [ "$(tool_version codex)" = none ] || exit 0
    url="https://github.com/openai/codex/releases/latest/download/codex-$(machine)-unknown-linux-musl.tar.gz"
    folder=$(mktemp -d)
    trap 'rm -rf "$folder"' EXIT
    curl -fsSL "$url" -o "$folder/codex.tar.gz"
    tar -xzf "$folder/codex.tar.gz" -C "$folder"
    found=$(find "$folder" -type f -name 'codex*' ! -name '*.tar.gz' | head -n 1)
    [ -n "$found" ] || fail "the Codex download had no program in it."
    install -d -o "$user" -g "$user" "$home/.local" "$home/.local/bin"
    install -m 755 -o "$user" -g "$user" "$found" "$home/.local/bin/codex"
    [ "$(tool_version codex)" != none ] || fail "Codex did not install."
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
            ( cd "$work" && as_user env CODEX_HOME="$work/codex-home" timeout 60 "$codex" sandbox linux --full-auto -- "$@" ) 2>&1
        }
        mkdir -p "$work/codex-home" && chown "$user" "$work/codex-home"
        outside=$home/.mantri-probe-outside
        rm -f "$outside"
        said=$(sandboxed /bin/sh -c 'touch inside' || true)
        sandboxed /bin/sh -c "touch '$outside'" >/dev/null || true
        if [ -f "$work/inside" ] && [ ! -e "$outside" ]; then
            say "codex_sandbox=yes"
        elif printf '%s' "$said" | grep -qiE 'usage:|unrecognized|unexpected argument'; then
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
        else
            say "codex_windows_programs=blocked"
        fi
    else
        say "codex_sandbox=absent"
        say "codex_windows_programs=absent"
    fi
    ;;

*)
    fail "usage: provision.sh <check|user|packages|wslconf|claude|codex|probe> <user> <drive>"
    ;;
esac
