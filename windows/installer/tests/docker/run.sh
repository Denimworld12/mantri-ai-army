#!/bin/sh
# The installer's Linux side, proven in Docker on a computer with no Windows.
#
#   windows/installer/tests/docker/run.sh <output folder> [--engine-tests]
#
# 1. Builds MANTRI's engine for Linux (`mantri-court`, Swift's standard
#    library linked in) in the official Swift image, as MANTRI for Windows
#    will ship it. With --engine-tests, also runs the engine's whole test
#    suite there, as an ordinary user.
# 2. Starts a fresh Ubuntu 24.04 container in place of MANTRI's WSL
#    distribution, with a stand-in for the Windows system drive at /mnt/c
#    (a cmd.exe that is a Windows program's first bytes, which Linux cannot
#    start), and runs the real installer against it (examples/docker_distro.rs):
#    Linux user, packages, wsl.conf (then a restart, as `wsl --shutdown`),
#    the engine sent on standard input, Claude Code and Codex from their
#    makers, and the protection probe. A second run must change nothing.
# 3. Turns on a stand-in for WSL interop the way WSL does it: a binfmt_misc
#    rule for Windows programs ("MZ"), here private to one user namespace so
#    nothing outside it changes. cmd.exe then "runs", as with interop on,
#    while wsl.conf still says off; the engine's probe must catch it by its
#    path, a link and a copy, and refuse SENAPATI.
#
# Everything is written to the output folder; the containers are removed.
# Needs Docker and the internet (apt, claude.ai, github.com).

set -eu

here=$(cd "$(dirname "$0")" && pwd)
installer=$(cd "$here/../.." && pwd)
repo=$(cd "$installer/../.." && pwd)
out=${1:?usage: run.sh <output folder> [--engine-tests]}
engine_tests=${2:-}
mkdir -p "$out"
out=$(cd "$out" && pwd)

tag=mantri-proof-$$
build=$tag-build
distro=$tag-distro
drive=$(mktemp -d)
cleanup() {
    docker rm -f "$build" "$distro" >/dev/null 2>&1 || true
    rm -rf "$drive"
}
trap cleanup EXIT

step() { printf '\n== %s\n' "$*"; }

step "Building the engine for Linux"
docker run -d --name "$build" swift:6.4.4-noble sleep infinity >/dev/null
(cd "$repo" && git ls-files -co --exclude-standard -z | COPYFILE_DISABLE=1 tar --null -T - -cf -) |
    docker exec -i "$build" sh -c 'mkdir -p /src && tar -xf - -C /src'
docker exec "$build" sh -c 'apt-get update -q >/dev/null && apt-get install -y -q --no-install-recommends libsqlite3-dev python3 >/dev/null'
docker exec "$build" sh -c 'cd /src && nice -n 10 swift build -c release --product mantri-court --static-swift-stdlib -j 4' 2>&1 | tail -n 3
docker exec "$build" sh -c 'cd /src && Scripts/package-linux-engine.sh .build/release /tmp/engine.tar.gz'
docker cp "$build:/tmp/engine.tar.gz" "$out/mantri-court.tar.gz"
uname_m=$(docker exec "$build" uname -m)
echo "engine: $out/mantri-court.tar.gz ($uname_m, $(wc -c <"$out/mantri-court.tar.gz" | tr -d ' ') bytes)"

if [ "$engine_tests" = --engine-tests ]; then
    step "The engine's test suite on Linux, as an ordinary user"
    set +e
    docker exec "$build" sh -c 'useradd --create-home tester && chown -R tester /src &&
        su tester -c "cd /src && nice -n 10 swift build -j 4 && nice -n 10 Scripts/test-leaves-nothing.sh"' >"$out/linux-engine-tests.log" 2>&1
    code=$?
    set -e
    tail -n 5 "$out/linux-engine-tests.log"
    echo "engine tests exit: $code"
    [ "$code" -eq 0 ] || exit 1
fi
docker rm -f "$build" >/dev/null

step "A fresh Ubuntu 24.04 in place of MANTRI's WSL distribution"
mkdir -p "$drive/Windows/System32"
printf 'MZ\220\000\003\000\000\000\004\000\000\000\377\377\000\000' >"$drive/Windows/System32/cmd.exe"
chmod 755 "$drive/Windows/System32/cmd.exe"
# bubblewrap needs user namespaces, which Docker's default seccomp and
# AppArmor profiles refuse and WSL allows. MANTRI_PROBE_WINDOWS_PROGRAMS=1
# makes the engine probe as in WSL, which only makes it stricter.
docker run -d --name "$distro" --hostname mantri-distro \
    --security-opt seccomp=unconfined --security-opt apparmor=unconfined --cap-add SYS_ADMIN \
    -e MANTRI_PROBE_WINDOWS_PROGRAMS=1 -v "$drive:/mnt/c:ro" \
    ubuntu:24.04 sleep infinity >/dev/null

step "The installer, run twice"
set +e
(cd "$installer" && nice -n 10 cargo run -q -j 4 --example docker_distro -- "$distro" "$out/mantri-court.tar.gz") >"$out/installer-run.json" 2>"$out/installer-run.err"
code=$?
set -e
cat "$out/installer-run.err"
python3 -c '
import json, sys
run = json.load(open(sys.argv[1]))
first = run["first"]
print("outcome:", first["outcome"], "| ran:", ", ".join(first["ran"]))
print("second run ran:", run["second"]["ran"], "| changed:", run["changed_on_second_run"])
for card in first["cards"]:
    print("  %-32s %-12s %s" % (card["title"], card["status"], card["message"][:110]))
p = first["protection"]
print("SENAPATI allowed:", p["senapati_allowed"])
print("sandboxes:", p["sandboxes"])
' "$out/installer-run.json" | tee "$out/installer-run.txt"
echo "installer exit: $code"
[ "$code" -eq 0 ] || exit 1

step "What it left in the Linux system"
docker exec "$distro" sh -c 'cat /etc/wsl.conf; echo; grep -A1 MANTRI /etc/fstab; echo; id mantri; ls -l /opt/mantri/bin /usr/local/bin/mantri-court; cat /opt/mantri/bin/engine.sha256; su - mantri -c "~/.local/bin/claude --version; ~/.local/bin/codex --version"' | tee "$out/distro-state.txt"
echo "bundled engine: $(shasum -a 256 "$out/mantri-court.tar.gz" | cut -d' ' -f1)" | tee -a "$out/distro-state.txt"

step "The engine's probe, with Windows programs off"
docker exec -u mantri -w /home/mantri "$distro" /usr/local/bin/mantri-court probe | tee "$out/probe-off.txt"

step "A stand-in for WSL interop switched on, private to one user namespace"
docker exec -u root "$distro" sh -c '
    printf "#!/bin/sh\n# Stands in for WSL: runs a Windows program it is handed.\nshift\n[ \"\$1\" = /c ] && shift\n[ \"\$1\" = echo ] && shift\necho \"\$@\"\n" >/usr/local/bin/fake-windows
    chmod 755 /usr/local/bin/fake-windows
    mkdir -p /tmp/leak && chmod 777 /tmp/leak'
set +e
docker exec -u root "$distro" unshare --user --map-root-user --mount sh -c '
    mount -t binfmt_misc binfmt_misc /proc/sys/fs/binfmt_misc &&
    echo ":WSLInterop:M::MZ::/usr/local/bin/fake-windows:F" >/proc/sys/fs/binfmt_misc/register &&
    echo "--- direct, as WSL would run it:" && /mnt/c/Windows/System32/cmd.exe /c echo a Windows program ran &&
    echo "--- the engine probe (wsl.conf still says interop is off):" &&
    MANTRI_DATA_DIR=/tmp/leak /usr/local/bin/mantri-court probe; echo "probe exit: $?";
    echo "--- as JSON:" && MANTRI_DATA_DIR=/tmp/leak /usr/local/bin/mantri-court probe --json;
    echo "--- inside Codex sandbox:" &&
    cd /tmp/leak && CODEX_HOME=/tmp/leak/codex-home /home/mantri/.local/bin/codex sandbox -P :workspace -- /mnt/c/Windows/System32/cmd.exe /c echo MANTRI-MARK 2>&1 | tail -n 3' >"$out/probe-interop-on.txt" 2>&1
set -e
cat "$out/probe-interop-on.txt"
grep -q '^probe exit: 1$' "$out/probe-interop-on.txt" || { echo "FAILED: the probe did not refuse with interop on"; exit 1; }
grep -q '"shut":false' "$out/probe-interop-on.txt" || { echo "FAILED: the probe did not report Windows programs open"; exit 1; }

step "Back in the Linux system as set up: interop still off"
docker exec -u mantri -w /home/mantri "$distro" /usr/local/bin/mantri-court probe >/dev/null && echo "probe exit: 0 (shut)"

step "Done: every check passed"
