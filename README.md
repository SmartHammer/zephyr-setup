# setup-zephyr-ws.sh

This script creates a self-contained Zephyr workspace for an application repository.

## Run it directly from the web (no local copy kept)

```sh
bash <(wget -qO- https://raw.githubusercontent.com/SmartHammer/zephyr-setup/main/setup-zephyr-ws.sh) \
     https://github.com/SmartHammer/Bike_Detection.git --dir ~/work
source ~/work/Bike_Detection-ws/activate.sh
cd ~/work/Bike_Detection-ws/Bike_Detection && west build && west flash
```

You can also pipe it: `wget -qO- <url> | bash -s -- <git-url> [options]`. With `curl`, use `curl -fsSL <url>`.

For reproducible setups, pin a release tag instead of `main`:
`https://raw.githubusercontent.com/SmartHammer/zephyr-setup/v1.0.0/setup-zephyr-ws.sh`

## Run it locally

```sh
./setup-zephyr-ws.sh https://github.com/SmartHammer/Bike_Detection.git [--dir ~/work]
```

## What it does
1. Clones the repo into `<repo>-ws/<repo>`.
2. Reads the **Zephyr version** from the app's `README.md`. It looks for `--mr vX.Y.Z` or "Zephyr RTOS X.Y.Z", and falls back to `find_package(Zephyr X.Y.Z)` in CMakeLists.txt.
3. Reads the **board** from `west build -b <board>` in the README.
4. Creates a Python venv in `.venv` with west and Zephyr's Python requirements. esptool is included, so ESP-IDF is not needed.
5. Runs `west init` at that version and uses a `manifest.project-filter` so that only the HAL the board needs, plus picolibc, is fetched (shallow). For Espressif boards it also fetches `hal_espressif` and its blobs.
6. Installs only the Zephyr SDK toolchain for the board's SoC into `zephyr-sdk-<ver>/`.
7. Writes `activate.sh` and sets the workspace's `build.board`, then runs a smoke build.

## Isolation
- The script never uses sudo or global pip, and writes nothing to `~/.cmake` (`west zephyr-export` is not used).
- The pip, Zephyr and ccache caches and XDG paths point into `<ws>/.cache`.
- `west sdk install` runs with `HOME=<ws>/.home`.
- Builds pass `-DCMAKE_FIND_USE_PACKAGE_REGISTRY=OFF`, so a Zephyr or SDK registered elsewhere on the host is never used.
- To remove everything, delete the `<repo>-ws` folder.

The host needs `git` and `python3` with venv. cmake and ninja are used from the host if present; otherwise they are installed into the venv. The SDK brings its own dtc.

## Options
`--board`, `--zephyr-version`, `--modules a,b` (extra west projects), `--branch`, `--dir`, `--no-build`, `--force`,
`--toolchain <name>` (skip auto-detection, e.g. `arm-zephyr-eabi`).

The architecture is taken from the Kconfig block of the SoC (with its CPU cluster), then its series, then its family, for example `config SOC_SERIES_ESP32S3 → select XTENSA`. If a SoC has cores of different architectures (e.g. rp2350a), give the core in the board target (`rpi_pico2/rp2350a/m33_0`) or use `--toolchain`.

Re-running the script is safe and quick, because finished steps are skipped. Exit code 2 means the workspace is fine but the app's own smoke build failed.
