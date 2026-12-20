#!/usr/bin/env bash
# setup-zephyr-ws.sh - create a self-contained Zephyr workspace for an app repo.
# Run with --help for usage. Can be run directly from the web:
#   bash <(wget -qO- https://raw.githubusercontent.com/SmartHammer/zephyr-setup/main/setup-zephyr-ws.sh) <git-url> [options]
#
# The whole script is wrapped in main() (called on the last line), so bash
# parses it completely before running anything; this makes `wget -O- | bash`
# safe against truncated downloads and child processes reading stdin.

set -euo pipefail

ZEPHYR_URL="https://github.com/zephyrproject-rtos/zephyr"
SDK_RELEASES_API="https://api.github.com/repos/zephyrproject-rtos/sdk-ng/releases/tags"

HELP=$(cat <<'EOF'
setup-zephyr-ws.sh - create a self-contained Zephyr workspace for an app repo.

Reads the Zephyr version and target board from the app's README.md, then
installs (inside <repo>-ws only) a Python venv with west, the Zephyr tree
at that version, only the HAL modules the board needs, and only the SDK
toolchain for that board. Nothing is written to $HOME or system paths.

Usage: setup-zephyr-ws.sh <git-url> [options]
  --dir <parent>            create workspace in <parent> (default: $PWD)
  --board <target>          override board from README (e.g. esp32s3_devkitc/esp32s3/procpu)
  --zephyr-version <x.y.z>  override Zephyr version from README
  --modules m1,m2           extra west projects to fetch (e.g. lvgl,mbedtls)
  --branch <ref>            branch/tag of the app repo to check out
  --toolchain <name>        SDK toolchain to install, skips auto-detection
                            (e.g. xtensa-espressif_esp32s3_zephyr-elf, arm-zephyr-eabi)
  --no-build                skip the smoke build at the end
  --force                   delete an existing workspace first (asks for confirmation)
  -h | --help               show this help

Remote use (no local copy kept):
  bash <(wget -qO- https://raw.githubusercontent.com/SmartHammer/zephyr-setup/main/setup-zephyr-ws.sh) <git-url> [options]
  wget -qO- https://raw.githubusercontent.com/SmartHammer/zephyr-setup/main/setup-zephyr-ws.sh | bash -s -- <git-url> [options]
EOF
)

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mWARN:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
usage() { printf '%s\n' "$HELP"; exit "${1:-0}"; }
have_tty() { { : </dev/tty; } 2>/dev/null; }

main() {

# ---------------------------------------------------------------- arguments
REPO_URL="" PARENT="$PWD" BOARD="" ZVER="" EXTRA_MODULES="" BRANCH="" TOOLCHAIN_OVERRIDE=""
DO_BUILD=1 FORCE=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dir)            PARENT="${2:?}"; shift 2 ;;
    --board)          BOARD="${2:?}"; shift 2 ;;
    --zephyr-version) ZVER="${2#v}"; shift 2 ;;
    --modules)        EXTRA_MODULES="${2:?}"; shift 2 ;;
    --branch)         BRANCH="${2:?}"; shift 2 ;;
    --toolchain)      TOOLCHAIN_OVERRIDE="${2:?}"; shift 2 ;;
    --no-build)       DO_BUILD=0; shift ;;
    --force)          FORCE=1; shift ;;
    -h|--help)        usage 0 ;;
    -*)               die "unknown option: $1 (see --help)" ;;
    *)                [[ -z "$REPO_URL" ]] || die "only one repository URL allowed"
                      REPO_URL="$1"; shift ;;
  esac
done
[[ -n "$REPO_URL" ]] || usage 1

for t in git python3; do command -v "$t" >/dev/null || die "'$t' is required on the host"; done
python3 -c 'import venv, ensurepip' 2>/dev/null \
  || die "python3 venv/ensurepip missing (Debian/Ubuntu: package python3-venv)"

# ------------------------------------------------------------ 1. name/clone
REPO_NAME="$(basename "${REPO_URL%/}")"; REPO_NAME="${REPO_NAME%.git}"
[[ -n "$REPO_NAME" ]] || die "cannot derive repository name from '$REPO_URL'"
mkdir -p "$PARENT"
WS="$(cd "$PARENT" && pwd)/${REPO_NAME}-ws"
APP="$WS/$REPO_NAME"

if [[ -e "$WS" && $FORCE -eq 1 ]]; then
  have_tty || die "--force needs a terminal to confirm deleting '$WS'"
  read -r -p "Delete existing workspace '$WS'? [y/N] " ans </dev/tty
  [[ "$ans" =~ ^[yY]$ ]] || die "aborted"
  rm -rf -- "$WS"
fi
mkdir -p "$WS"

# 3. Keep every tool's cache/config inside the workspace.
export XDG_CACHE_HOME="$WS/.cache" XDG_CONFIG_HOME="$WS/.config" XDG_DATA_HOME="$WS/.local/share"
export PIP_CACHE_DIR="$WS/.cache/pip" PIP_DISABLE_PIP_VERSION_CHECK=1 PIP_REQUIRE_VIRTUALENV=1
export WS_HOME="$WS/.home"                    # fake HOME for tools that insist on ~
mkdir -p "$XDG_CACHE_HOME" "$XDG_CONFIG_HOME" "$XDG_DATA_HOME" "$WS_HOME"

if [[ -d "$APP/.git" ]]; then
  log "App repository already cloned: $APP"
else
  log "Cloning $REPO_URL -> $APP"
  git clone ${BRANCH:+--branch "$BRANCH"} "$REPO_URL" "$APP"
fi

# ---------------------------------------------------------- 2. parse README
README="$(find "$APP" -maxdepth 1 -iname 'readme.md' | head -n1)"
if [[ -z "$ZVER" ]]; then
  if [[ -n "$README" ]]; then
    ZVER="$(grep -oE -- '--mr[ =]v?[0-9]+\.[0-9]+\.[0-9]+' "$README" | head -n1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || true)"
    [[ -n "$ZVER" ]] || ZVER="$(grep -oiE 'zephyr( rtos)?\*{0,2} v?[0-9]+\.[0-9]+\.[0-9]+' "$README" \
                               | head -n1 | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || true)"
  fi
  [[ -n "$ZVER" || ! -f "$APP/CMakeLists.txt" ]] || \
    ZVER="$(grep -oE 'find_package\(Zephyr +[0-9]+\.[0-9]+\.[0-9]+' "$APP/CMakeLists.txt" | grep -oE '[0-9]+\.[0-9]+\.[0-9]+' || true)"
fi
[[ -n "$ZVER" ]] || die "Zephyr version not found in README.md/CMakeLists.txt; pass --zephyr-version"

if [[ -z "$BOARD" && -n "$README" ]]; then
  BOARD="$(grep -oE -- '(^|[[:space:]])(-b|--board)[ =][A-Za-z0-9_./@-]+' "$README" | head -n1 \
           | sed -E 's/^[[:space:]]*(-b|--board)[ =]//' || true)"
fi
[[ -n "$BOARD" ]] || die "target board not found in README.md (looked for 'west build -b <board>'); pass --board"

BOARD_NAME="${BOARD%%[/@]*}"           # esp32s3_devkitc
QUALIFIER="${BOARD#*/}"; [[ "$QUALIFIER" != "$BOARD" ]] || QUALIFIER=""
SOC="${QUALIFIER%%/*}"                 # esp32s3 (may be empty)
log "Workspace : $WS"
log "Zephyr    : v$ZVER"
log "Board     : $BOARD"

# -------------------------------------------------------------- 4. venv/west
VENV="$WS/.venv"
if [[ ! -x "$VENV/bin/python" ]]; then
  log "Creating Python venv in $VENV"
  python3 -m venv "$VENV"
fi
# shellcheck disable=SC1091
source "$VENV/bin/activate"
python -m pip install -q --upgrade pip wheel
python -m pip install -q west

need_pip_cmake=0
if command -v cmake >/dev/null; then
  cm_ver="$(cmake --version | head -n1 | grep -oE '[0-9]+\.[0-9]+(\.[0-9]+)?')"
  [[ "$(printf '%s\n3.20.5\n' "$cm_ver" | sort -V | head -n1)" == "3.20.5" ]] || need_pip_cmake=1
else need_pip_cmake=1; fi
if [[ $need_pip_cmake -eq 1 ]]; then log "Installing cmake into venv"; python -m pip install -q cmake; fi
command -v ninja >/dev/null || { log "Installing ninja into venv"; python -m pip install -q ninja; }
command -v dtc   >/dev/null || warn "dtc not found: devicetree lint checks are skipped (build still works)"
command -v gperf >/dev/null || warn "gperf not found: only needed for CONFIG_USERSPACE builds"

cd "$WS"

# ------------------------------------------------------------- 5. west init
if [[ ! -d "$WS/.west" ]]; then
  log "west init (zephyr v$ZVER)"
  west init -m "$ZEPHYR_URL" --mr "v$ZVER" "$WS"
else
  cur="$(git -C "$WS/zephyr" describe --tags --exact-match 2>/dev/null || true)"
  [[ -z "$cur" || "$cur" == "v$ZVER" ]] || warn "workspace has zephyr $cur but README wants v$ZVER (use --force to rebuild)"
fi
[[ -f "$WS/zephyr/west.yml" ]] || die "zephyr manifest missing; west init failed?"

# ------------------------------------------------------ 6. resolve SoC/arch
# Match the name written in board.yml: the folder is not always named like the
# board (qemu_cortex_m3 lives in boards/qemu/cortex_m3).
BOARD_YML="$(python - "$BOARD_NAME" "$WS/zephyr/boards" "$APP/boards" <<'PYEOF'
import os, sys, yaml
name, roots = sys.argv[1], sys.argv[2:]
for root in roots:
    for dp, dn, fn in os.walk(root):
        dn.sort()
        if "board.yml" not in fn:
            continue
        path = os.path.join(dp, "board.yml")
        with open(path) as f:
            y = yaml.safe_load(f) or {}
        boards = y.get("boards") or [y.get("board") or {}]
        if any(b.get("name") == name for b in boards):
            print(path)
            sys.exit(0)
PYEOF
)"
[[ -n "$BOARD_YML" ]] || die "board '$BOARD_NAME' not found in zephyr v$ZVER"
VENDOR="$(grep -m1 -E '^[[:space:]]*vendor:' "$BOARD_YML" | awk '{print $2}')"
if [[ -z "$SOC" ]]; then
  SOC="$(grep -A3 -E '^[[:space:]]*socs:' "$BOARD_YML" | grep -m1 -E 'name:' | awk '{print $NF}')"
fi
REST="${QUALIFIER#*/}"; [[ "$REST" != "$QUALIFIER" ]] || REST=""
CLUSTER="${REST%%/*}"                  # procpu, m33_0, ... (may be empty)
ARCH=""
if [[ -n "$TOOLCHAIN_OVERRIDE" ]]; then
  ARCH="(from --toolchain)"
else
  # Deterministic: parse soc.yml for family/series, then pick the arch that
  # the Kconfig block of the SoC (+cluster), series or family selects.
  ARCH="$(python - "$SOC" "$CLUSTER" "$WS/zephyr/soc" "$APP/soc" <<'PYEOF'
import os, re, sys, yaml
soc, cluster, roots = sys.argv[1].lower(), sys.argv[2].lower(), sys.argv[3:]
ARCHES = {"XTENSA", "RISCV", "ARM64", "ARM", "X86", "ARC", "SPARC", "MIPS", "NIOS2", "POSIX", "RX"}

def find_soc():
    for root in roots:
        for dp, dn, fn in os.walk(root):
            dn.sort()
            if "soc.yml" not in fn:
                continue
            with open(os.path.join(dp, "soc.yml")) as f:
                y = yaml.safe_load(f) or {}
            def socs(lst): return [s.get("name", "").lower() for s in (lst or [])]
            for fam in y.get("family", []) or []:
                for ser in fam.get("series", []) or []:
                    if soc in socs(ser.get("socs")):
                        return dp, fam["name"], ser["name"]
                if soc in socs(fam.get("socs")):
                    return dp, fam["name"], None
            for ser in y.get("series", []) or []:
                if soc in socs(ser.get("socs")):
                    return dp, None, ser["name"]
            if soc in socs(y.get("socs")):
                return dp, None, None
    return None

hit = find_soc()
if not hit:
    sys.exit(f"SoC '{soc}' not found in any soc.yml")
socdir, family, series = hit

# Kconfig symbol -> set of unconditionally selected architectures.
selects = {}
cfg_re = re.compile(r"^\s*(?:menu)?config\s+(\w+)")
sel_re = re.compile(r"^\s*select\s+(\w+)\s*(?:#.*)?$")
for dp, dn, fn in os.walk(socdir):
    dn.sort()
    for name in sorted(fn):
        if not name.startswith("Kconfig"):
            continue
        sym = None
        with open(os.path.join(dp, name), errors="replace") as f:
            for line in f:
                m = cfg_re.match(line)
                if m:
                    sym = m.group(1).upper()
                    continue
                if not line.strip() or not line[0].isspace():
                    sym = None
                    continue
                m = sel_re.match(line)
                if sym and m and m.group(1) in ARCHES:
                    selects.setdefault(sym, set()).add(m.group(1).lower())

up = lambda s: re.sub(r"[^A-Za-z0-9]", "_", s).upper()
levels = []
if cluster:
    levels.append(f"SOC_{up(soc)}_{up(cluster)}")
levels.append(f"SOC_{up(soc)}")
if series:
    levels.append(f"SOC_SERIES_{up(series)}")
if family:
    levels.append(f"SOC_FAMILY_{up(family)}")
for sym in levels:
    arches = selects.get(sym)
    if not arches:
        continue
    if len(arches) > 1:
        sys.exit(f"ambiguous architecture for {sym}: {sorted(arches)}")
    print(arches.pop())
    sys.exit(0)
sys.exit(f"no architecture selected by {', '.join(levels)} under {socdir}")
PYEOF
)" || die "could not determine architecture for '$BOARD' (see message above); pass --toolchain <name>"
fi
log "SoC/arch  : $SOC / $ARCH (vendor: ${VENDOR:-?})"

# ----------------------------------------------------- 5b. module selection
MODULES=(picolibc)
case "$SOC" in
  esp32*)                          MODULES+=(hal_espressif) ;;
  nrf*)                            MODULES+=(hal_nordic cmsis_6 cmsis) ;;
  stm32*)                          MODULES+=(hal_stm32 cmsis_6 cmsis) ;;
  rp2040|rp2350*)                  MODULES+=(hal_rpi_pico cmsis_6 cmsis) ;;
  mimx*|lpc*|mk*|mcx*|imx*|kinetis*) MODULES+=(hal_nxp cmsis_6 cmsis) ;;
  atsam*|samd*|same*|saml*|sam*)   MODULES+=(hal_atmel cmsis_6 cmsis) ;;
  efr32*|efm32*|siwg*)             MODULES+=(hal_silabs cmsis_6 cmsis) ;;
  cc13*|cc26*|cc32*|msp*)          MODULES+=(hal_ti cmsis_6 cmsis) ;;
  ra*|r7f*|rz*)                    MODULES+=(hal_renesas cmsis_6 cmsis) ;;
  gd32*)                           MODULES+=(hal_gigadevice cmsis_6 cmsis) ;;
  max*)                            MODULES+=(hal_adi cmsis_6 cmsis) ;;
  *) [[ "$ARCH" == arm ]] && MODULES+=(cmsis_6 cmsis) ;;
esac
# Projects named in the app's own west.yml (if any) and --modules.
if [[ -f "$APP/west.yml" ]]; then
  while read -r m; do MODULES+=("$m"); done < <(grep -oE '^[[:space:]]*-[[:space:]]*name:[[:space:]]*[A-Za-z0-9_.-]+' "$APP/west.yml" | awk '{print $NF}')
fi
IFS=',' read -r -a _extra <<< "$EXTRA_MODULES"; MODULES+=("${_extra[@]}")
# Keep only names that exist in this zephyr's manifest.
AVAILABLE="$(west list -f '{name}' --all 2>/dev/null || true)"
SELECTED=()
for m in "${MODULES[@]}"; do
  [[ -n "$m" ]] || continue
  if grep -qx "$m" <<< "$AVAILABLE"; then
    [[ " ${SELECTED[*]-} " == *" $m "* ]] || SELECTED+=("$m")
  else
    warn "module '$m' not in zephyr v$ZVER manifest, skipped"
  fi
done
FILTER="-.*"; for m in "${SELECTED[@]}"; do FILTER+=",+$m"; done
log "Modules   : ${SELECTED[*]}"
west config manifest.project-filter -- "$FILTER"
log "west update (shallow, selected modules only)"
west update --narrow --fetch-opt=--depth=1

# ---------------------------------------------------- 7. python requirements
log "Installing Zephyr Python requirements into venv"
if west packages --help >/dev/null 2>&1; then
  west packages pip --install
else
  python -m pip install -q -r "$WS/zephyr/scripts/requirements.txt"
fi
if [[ " ${SELECTED[*]} " == *" hal_espressif "* ]]; then
  log "Fetching Espressif binary blobs into the workspace"
  if ! west blobs fetch hal_espressif --auto-accept 2>/dev/null; then
    if have_tty; then west blobs fetch hal_espressif </dev/tty
    else west blobs fetch hal_espressif </dev/null; fi
  fi
fi

# ------------------------------------------------------------ 8. SDK/toolchain
SDK_VERSION="$(tr -d '[:space:]' < "$WS/zephyr/SDK_VERSION")"
SDK_DIR="$WS/zephyr-sdk-$SDK_VERSION"
case "$ARCH" in
  xtensa)  TOOLCHAIN="xtensa-${VENDOR:-espressif}_${SOC}_zephyr-elf" ;;
  riscv)   TOOLCHAIN="riscv64-zephyr-elf" ;;
  arm)     TOOLCHAIN="arm-zephyr-eabi" ;;
  arm64)   TOOLCHAIN="aarch64-zephyr-elf" ;;
  x86)     TOOLCHAIN="x86_64-zephyr-elf" ;;
  *)       TOOLCHAIN="${ARCH}-zephyr-elf" ;;
esac
[[ -z "$TOOLCHAIN_OVERRIDE" ]] || TOOLCHAIN="$TOOLCHAIN_OVERRIDE"
# Validate against the release's asset list (best effort; needs network).
assets="$(python - "$SDK_RELEASES_API/v$SDK_VERSION" <<'PY' 2>/dev/null || true
import json, sys, urllib.request
with urllib.request.urlopen(sys.argv[1], timeout=30) as r:
    for a in json.load(r)["assets"]:
        print(a["name"])
PY
)"
if [[ -n "$assets" ]] && ! grep -q -- "$TOOLCHAIN" <<< "$assets"; then
  die "toolchain '$TOOLCHAIN' not in SDK v$SDK_VERSION. Available: $(grep -oE 'linux-x86_64_[a-z0-9_-]+zephyr-e[a-z]+' <<< "$assets" | sed 's/linux-x86_64_//' | sort -u | tr '\n' ' ')"
fi
log "SDK       : v$SDK_VERSION, toolchain $TOOLCHAIN -> $SDK_DIR"
CC_BIN="$SDK_DIR/gnu/$TOOLCHAIN/bin/$TOOLCHAIN-gcc"
if [[ -x "$CC_BIN" ]]; then
  log "SDK toolchain already installed"
else
  # HOME redirected: the SDK's setup registers a CMake package under ~/.cmake.
  ( cd "$WS/zephyr" && HOME="$WS_HOME" west sdk install -d "$SDK_DIR" -t "$TOOLCHAIN" )
  [[ -x "$CC_BIN" ]] || die "SDK install finished but compiler is missing: $CC_BIN"
fi

# --------------------------------------------------------- 9. activation
# A plain `source .venv/bin/activate` must be enough, so the Zephyr environment
# is appended to the venv's own activate script. The block is replaced on every
# run (idempotent). The workspace root is derived from $VIRTUAL_ENV.
sed -i '/^# >>> zephyr-ws-env/,/^# <<< zephyr-ws-env/d' "$VENV/bin/activate"
cat >> "$VENV/bin/activate" <<EOF

# >>> zephyr-ws-env (added by setup-zephyr-ws.sh; replaced on re-run)
export ZEPHYR_WS="\$(cd "\$VIRTUAL_ENV/.." && pwd)"
export ZEPHYR_BASE="\$ZEPHYR_WS/zephyr"
export ZEPHYR_SDK_INSTALL_DIR="\$ZEPHYR_WS/zephyr-sdk-$SDK_VERSION"
export ZEPHYR_TOOLCHAIN_VARIANT=zephyr
export XDG_CACHE_HOME="\$ZEPHYR_WS/.cache"
export XDG_CONFIG_HOME="\$ZEPHYR_WS/.config"
export XDG_DATA_HOME="\$ZEPHYR_WS/.local/share"
export PIP_CACHE_DIR="\$ZEPHYR_WS/.cache/pip"
export PIP_REQUIRE_VIRTUALENV=1
if [ -n "\${BASH_VERSION-}" ] && declare -f deactivate >/dev/null 2>&1; then
  eval "_zws_orig_\$(declare -f deactivate)"
  deactivate() {
    if [ "\${1-}" != "nondestructive" ]; then
      unset ZEPHYR_WS ZEPHYR_BASE ZEPHYR_SDK_INSTALL_DIR ZEPHYR_TOOLCHAIN_VARIANT \\
            XDG_CACHE_HOME XDG_CONFIG_HOME XDG_DATA_HOME PIP_CACHE_DIR PIP_REQUIRE_VIRTUALENV
    fi
    _zws_orig_deactivate "\$@"
    if [ "\${1-}" != "nondestructive" ]; then unset -f _zws_orig_deactivate; fi
  }
fi
# <<< zephyr-ws-env
EOF

# Kept for convenience: sourcing it just activates the venv.
cat > "$WS/activate.sh" <<EOF
# Source this file:  source "$WS/activate.sh"   (same as: source "$WS/.venv/bin/activate")
source "\$(cd "\$(dirname "\${BASH_SOURCE[0]:-\$0}")" && pwd)/.venv/bin/activate"
EOF
chmod +x "$WS/activate.sh"

# Workspace-local west defaults. The CMake user package registry is ignored so
# builds never pick up a Zephyr/SDK registered elsewhere on the host; the SDK is
# therefore passed explicitly, which also works without any env var set.
west config build.board "$BOARD"
west config build.cmake-args -- "-DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF -DZEPHYR_SDK_INSTALL_DIR=$SDK_DIR"

# ------------------------------------------------------------ 10. smoke build
if [[ $DO_BUILD -eq 1 ]]; then
  log "Smoke build: west build -b $BOARD $APP"
  # shellcheck disable=SC1091
  source "$WS/activate.sh"
  west build -p always -b "$BOARD" -d "$APP/build" "$APP" \
    || BUILD_FAILED=1
fi

cat <<EOF

$(log "Workspace ready")
  Workspace : $WS
  Zephyr    : v$ZVER
  Board     : $BOARD  (SoC $SOC, $ARCH)
  Modules   : ${SELECTED[*]}
  SDK       : v$SDK_VERSION ($TOOLCHAIN)

  source "$WS/.venv/bin/activate"   # also sets ZEPHYR_BASE, ZEPHYR_SDK_INSTALL_DIR, ...
  cd "$APP" && west build && west flash
EOF

if [[ ${BUILD_FAILED:-0} -eq 1 ]]; then
  warn "The workspace is installed, but the smoke build of the app failed (see output above)."
  warn "This is an app problem, not a setup problem. Re-check with: west build -b $BOARD $APP"
  exit 2
fi
}

main "$@"
