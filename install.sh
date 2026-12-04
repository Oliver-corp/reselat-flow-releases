#!/bin/sh
# RESELAT cross-platform installer (macOS / Linux / Windows Git Bash).
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/Oliver-corp/reselat-flow-releases/main/install.sh | sh
# Optional env vars:
#   RESELAT_VERSION      Install a specific version (e.g. 0.1.174); default: latest
#   RESELAT_INSTALL_DIR  Override install destination directory
#   RESELAT_REPO         Override GitHub repo (default: Oliver-corp/reselat-flow-releases)
#   RESELAT_BASE_URL     Override release download base URL (for testing)

set -eu

REPO="${RESELAT_REPO:-Oliver-corp/reselat-flow-releases}"
VERSION="${RESELAT_VERSION:-}"
APP_NAME="reselat"

say() {
  printf '[reselat-install] %s\n' "$*"
}

fail() {
  printf '[reselat-install] Error: %s\n' "$*" >&2
  exit 1
}

need_cmd() {
  command -v "$1" >/dev/null 2>&1 || fail "Required command not found: $1"
}

download() {
  _url="$1"
  _out="$2"
  if [ -n "${RESELAT_BASE_URL:-}" ]; then
    curl -fsSL "$_url" -o "$_out"
  else
    curl -fsSL --proto '=https' --tlsv1.2 "$_url" -o "$_out"
  fi
}

# Compute SHA-512 of file encoded in standard Base64 (matching electron-builder latest-*.yml).
sha512_base64() {
  _file="$1"
  if command -v openssl >/dev/null 2>&1; then
    openssl dgst -sha512 -binary "$_file" | openssl base64 -A
  elif command -v python3 >/dev/null 2>&1; then
    python3 -c 'import base64, hashlib, sys; print(base64.b64encode(hashlib.sha512(open(sys.argv[1], "rb").read()).digest()).decode())' "$_file"
  elif command -v shasum >/dev/null 2>&1 && command -v xxd >/dev/null 2>&1 && command -v base64 >/dev/null 2>&1; then
    shasum -a 512 "$_file" | awk '{print $1}' | xxd -r -p | base64 | tr -d '\n'
  else
    fail "Cannot verify SHA-512: requires openssl, python3, or shasum+xxd+base64."
  fi
}

verify_sha512() {
  _file="$1"
  _expected="$2"
  [ -n "$_expected" ] || fail "Manifest did not provide a sha512 checksum; aborting."
  _actual="$(sha512_base64 "$_file")"
  if [ "$_actual" != "$_expected" ]; then
    fail "SHA-512 checksum mismatch! Expected ${_expected}, got ${_actual}. Aborting installation."
  fi
  say "SHA-512 checksum verified."
}

# Parse version + matching file (url + sha512) from electron-builder latest-*.yml.
# Prints: <version>|<url>|<sha512>
parse_manifest() {
  _yml="$1"
  _pattern="$2"
  awk -v pat="$_pattern" '
    /^version:[[:space:]]*/ {
      v = $0
      sub(/^version:[[:space:]]*/, "", v)
      gsub(/["\047\r]/, "", v)
      version = v
    }
    /^[[:space:]]*-[[:space:]]*url:[[:space:]]*/ {
      u = $0
      sub(/^[[:space:]]*-[[:space:]]*url:[[:space:]]*/, "", u)
      gsub(/["\047\r]/, "", u)
      cur_url = u
      cur_sha = ""
    }
    /^[[:space:]]*sha512:[[:space:]]*/ {
      s = $0
      sub(/^[[:space:]]*sha512:[[:space:]]*/, "", s)
      gsub(/["\047\r]/, "", s)
      if (cur_url != "") {
        cur_sha = s
        if (cur_url ~ pat && matched_url == "") {
          matched_url = cur_url
          matched_sha = cur_sha
        }
      }
    }
    /^path:[[:space:]]*/ {
      p = $0
      sub(/^path:[[:space:]]*/, "", p)
      gsub(/["\047\r]/, "", p)
      top_path = p
    }
    /^sha512:[[:space:]]*/ {
      s = $0
      sub(/^sha512:[[:space:]]*/, "", s)
      gsub(/["\047\r]/, "", s)
      top_sha = s
    }
    END {
      if (matched_url == "" && top_path != "" && top_path ~ pat) {
        matched_url = top_path
        matched_sha = top_sha
      }
      if (version != "" && matched_url != "" && matched_sha != "") {
        printf "%s|%s|%s\n", version, matched_url, matched_sha
      }
    }
  ' "$_yml"
}

detect_os() {
  _u="$(uname -s)"
  case "$_u" in
    Darwin) echo "mac" ;;
    Linux) echo "linux" ;;
    MINGW*|MSYS*|CYGWIN*) echo "win" ;;
    *) fail "Unsupported operating system: $_u" ;;
  esac
}

detect_arch() {
  _os="$1"
  _m="$(uname -m)"
  if [ "$_os" = "mac" ] && [ "$_m" = "x86_64" ]; then
    # Detect Apple Silicon even when invoked inside a Rosetta-translated shell.
    if [ "$(sysctl -n sysctl.proc_translated 2>/dev/null || echo 0)" = "1" ]; then
      echo "arm64"
      return
    fi
  fi
  case "$_m" in
    arm64|aarch64) echo "arm64" ;;
    x86_64|amd64) echo "x64" ;;
    *) fail "Unsupported CPU architecture: $_m" ;;
  esac
}

release_base_url() {
  if [ -n "${RESELAT_BASE_URL:-}" ]; then
    printf '%s' "${RESELAT_BASE_URL%/}"
  elif [ -n "$VERSION" ]; then
    printf 'https://github.com/%s/releases/download/v%s' "$REPO" "$VERSION"
  else
    printf 'https://github.com/%s/releases/latest/download' "$REPO"
  fi
}

install_mac() {
  _dmg="$1"
  _dest_dir="${RESELAT_INSTALL_DIR:-/Applications}"
  if [ ! -w "$_dest_dir" ] 2>/dev/null; then
    _dest_dir="$HOME/Applications"
    mkdir -p "$_dest_dir"
    say "/Applications is not writable; installing to ${_dest_dir} instead."
  fi
  _mount_dir="${TMP_DIR}/mnt"
  mkdir -p "$_mount_dir"
  say "Mounting disk image..."
  hdiutil attach "$_dmg" -nobrowse -quiet -mountpoint "$_mount_dir"
  MOUNT_POINT="$_mount_dir"

  _src_app="${_mount_dir}/${APP_NAME}.app"
  [ -d "$_src_app" ] || fail "Expected ${APP_NAME}.app inside disk image, not found."

  _target_app="${_dest_dir}/${APP_NAME}.app"
  if [ -d "$_target_app" ]; then
    say "Replacing existing ${_target_app}..."
    rm -rf "$_target_app"
  fi
  say "Copying ${APP_NAME}.app to ${_dest_dir}..."
  ditto "$_src_app" "$_target_app"

  hdiutil detach "$_mount_dir" -quiet || true
  MOUNT_POINT=""

  say "Installed RESELAT to ${_target_app}"

  # Honest code-signature check (never bypasses quarantine via xattr).
  if command -v codesign >/dev/null 2>&1; then
    if ! codesign --verify --deep --strict "$_target_app" >/dev/null 2>&1; then
      say "Note: This build is not yet signed/notarized with an Apple Developer ID."
      say "If macOS Gatekeeper blocks first launch, open System Settings -> Privacy & Security and click 'Open Anyway'."
    fi
  fi
}

install_linux() {
  _appimage="$1"
  _dest_dir="${RESELAT_INSTALL_DIR:-$HOME/.local/bin}"
  mkdir -p "$_dest_dir"
  _target="${_dest_dir}/${APP_NAME}"
  cp "$_appimage" "$_target"
  chmod 0755 "$_target"
  say "Installed RESELAT AppImage to ${_target}"
  case ":${PATH:-}:" in
    *":${_dest_dir}:"*) ;;
    *)
      say "Add ${_dest_dir} to your PATH to launch '${APP_NAME}' from any terminal:"
      say "  export PATH=\"${_dest_dir}:\$PATH\""
      ;;
  esac
}

install_win_bash() {
  _exe="$1"
  say "Running silent NSIS installer..."
  "$_exe" /S
  say "RESELAT installation completed."
}

main() {
  need_cmd curl
  need_cmd awk

  OS="$(detect_os)"
  ARCH="$(detect_arch "$OS")"
  BASE_URL="$(release_base_url)"

  say "Detected platform: ${OS}/${ARCH}"

  TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/reselat-install.XXXXXX")"
  MOUNT_POINT=""
  cleanup() {
    if [ -n "${MOUNT_POINT:-}" ]; then
      hdiutil detach "$MOUNT_POINT" -quiet >/dev/null 2>&1 || true
    fi
    rm -rf "$TMP_DIR"
  }
  trap cleanup EXIT INT TERM

  case "$OS" in
    mac)
      MANIFEST="latest-mac.yml"
      PATTERN="-${ARCH}\\.dmg$"
      ;;
    linux)
      [ "$ARCH" = "x64" ] || fail "Linux builds are currently published for x64 only (detected: ${ARCH})."
      MANIFEST="latest-linux.yml"
      PATTERN="\\.AppImage$"
      ;;
    win)
      [ "$ARCH" = "x64" ] || fail "Windows builds are currently published for x64 only (detected: ${ARCH})."
      MANIFEST="latest.yml"
      PATTERN="-setup\\.exe$"
      ;;
  esac

  MANIFEST_PATH="${TMP_DIR}/${MANIFEST}"
  say "Fetching manifest ${BASE_URL}/${MANIFEST}..."
  download "${BASE_URL}/${MANIFEST}" "$MANIFEST_PATH" || fail "Failed to download ${MANIFEST} from ${BASE_URL}."

  PARSED="$(parse_manifest "$MANIFEST_PATH" "$PATTERN")"
  [ -n "$PARSED" ] || fail "Could not find a matching ${OS}/${ARCH} package entry in ${MANIFEST}."

  REL_VERSION="$(printf '%s' "$PARSED" | cut -d'|' -f1)"
  ASSET_NAME="$(printf '%s' "$PARSED" | cut -d'|' -f2)"
  EXPECTED_SHA512="$(printf '%s' "$PARSED" | cut -d'|' -f3)"

  # When RESELAT_VERSION is unset and we fetched via /releases/latest/download, pin asset download to v<REL_VERSION>.
  if [ -n "${RESELAT_BASE_URL:-}" ]; then
    ASSET_URL="${BASE_URL}/${ASSET_NAME}"
  else
    ASSET_URL="https://github.com/${REPO}/releases/download/v${REL_VERSION}/${ASSET_NAME}"
  fi

  ASSET_PATH="${TMP_DIR}/${ASSET_NAME}"
  say "Downloading RESELAT v${REL_VERSION} (${ASSET_NAME})..."
  download "$ASSET_URL" "$ASSET_PATH" || fail "Failed to download ${ASSET_URL}."

  verify_sha512 "$ASSET_PATH" "$EXPECTED_SHA512"

  case "$OS" in
    mac) install_mac "$ASSET_PATH" ;;
    linux) install_linux "$ASSET_PATH" ;;
    win) install_win_bash "$ASSET_PATH" ;;
  esac
}

main "$@"
