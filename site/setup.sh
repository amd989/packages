#!/bin/sh
#
# Bootstrap packages.alejandro.md.
#
#   Debian / Raspbian   curl -fsSL @@BASE_URL@@/setup.sh | sudo sh
#   Fedora / EL         curl -fsSL @@BASE_URL@@/setup.sh | sudo sh
#   FreeBSD             fetch -qo - @@BASE_URL@@/setup.sh | sh
#   OpenWrt             wget -qO - @@BASE_URL@@/setup.sh | sh
#
# One script, one URL, four package managers. On apt and dnf it installs a
# small release package that then owns the source definition, so later
# changes arrive as a normal upgrade rather than another curl into a shell.

set -e

BASE="@@BASE_URL@@"

die() { echo "$*" >&2; exit 1; }

fetch_to() {
  # $1 url, $2 destination
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL "$1" -o "$2"
  elif command -v fetch >/dev/null 2>&1; then
    fetch -qo "$2" "$1"
  elif command -v wget >/dev/null 2>&1; then
    wget -qO "$2" "$1"
  else
    die "Need one of curl, fetch or wget."
  fi
}

require_root() {
  if [ "$(id -u)" -ne 0 ]; then
    die "This script needs root. Re-run it with sudo."
  fi
}

# ---------------------------------------------------------------- Debian

setup_apt() {
  require_root

  CODENAME=""
  if [ -r /etc/os-release ]; then
    CODENAME="$(. /etc/os-release 2>/dev/null; printf '%s' "${VERSION_CODENAME:-}")"
  fi
  if [ -z "$CODENAME" ] && command -v lsb_release >/dev/null 2>&1; then
    CODENAME="$(lsb_release -cs 2>/dev/null || true)"
  fi

  case "$CODENAME" in
    bookworm|trixie) SUITE="$CODENAME" ;;
    *) die "No packages are built for '${CODENAME:-unknown}'. Supported: bookworm, trixie." ;;
  esac

  ARCH="$(dpkg --print-architecture)"
  case "$ARCH" in
    amd64|arm64|armhf|armel) ;;
    *) die "No packages are built for architecture '$ARCH'." ;;
  esac

  BOOT_KEY=/usr/share/keyrings/alejandro-md-bootstrap.asc
  # The same path alejandro-md-keyring manages, so its postinst replaces this
  # definition rather than adding a second one. Two sources for one repository
  # with different Signed-By values make apt refuse to read any source at all,
  # which breaks hooks that run during the install, and every later apt call
  # if this script is run again on a configured machine.
  SRC=/etc/apt/sources.list.d/alejandro-md.sources

  # Left behind by earlier versions of this script when they hit that conflict.
  rm -f /etc/apt/sources.list.d/alejandro-md-bootstrap.sources

  echo "Fetching the signing key"
  mkdir -p /usr/share/keyrings
  fetch_to "$BASE/gpg.key" "$BOOT_KEY"
  chmod 0644 "$BOOT_KEY"

  # apt reads an armored key directly when the file is named .asc, so this
  # needs no gnupg just to dearmor it.
  cat > "$SRC" <<EOF
Types: deb
URIs: $BASE/deb
Suites: $SUITE
Components: main
Architectures: $ARCH
Signed-By: $BOOT_KEY
EOF
  chmod 0644 "$SRC"

  echo "Updating package lists"
  apt-get update -o Dir::Etc::sourcelist="$SRC" \
                 -o Dir::Etc::sourceparts="-" \
                 -o APT::Get::List-Cleanup="0"

  echo "Installing alejandro-md-keyring"
  # --reinstall so the postinst rewrites the source even when the package is
  # already present. It has no effect on a first install.
  apt-get install -y --reinstall alejandro-md-keyring

  # The source now points at the key the package owns.
  rm -f "$BOOT_KEY"
  apt-get update

  echo
  echo "Done. $BASE is configured for $SUITE/$ARCH."
  echo "    sudo apt install mariner3d"
}

# ------------------------------------------------------------------- RPM

setup_rpm() {
  require_root

  if command -v dnf >/dev/null 2>&1; then
    PM=dnf
  else
    PM=yum
  fi

  echo "Importing the signing key"
  TMPKEY="$(mktemp)"
  fetch_to "$BASE/gpg.key" "$TMPKEY"
  rpm --import "$TMPKEY"
  rm -f "$TMPKEY"

  # A minimal definition, just enough to install the release package that
  # then replaces it with its own managed copy.
  cat > /etc/yum.repos.d/alejandro-md-bootstrap.repo <<EOF
[alejandro-md-bootstrap]
name=Alejandro Mora Packages (bootstrap)
baseurl=$BASE/rpm/
enabled=1
gpgcheck=1
repo_gpgcheck=1
gpgkey=$BASE/gpg.key
EOF

  echo "Installing alejandro-md-release"
  $PM -y install alejandro-md-release

  rm -f /etc/yum.repos.d/alejandro-md-bootstrap.repo
  # dnf keeps the key for repomd.xml apart from the rpm keyring and would ask
  # about it on the first run. It is the key imported above.
  $PM -q -y makecache >/dev/null 2>&1 || true

  echo
  echo "Done. $BASE is configured."
  echo "    sudo $PM install unifi-gateway"
}

# --------------------------------------------------------------- FreeBSD

setup_pkg() {
  require_root

  mkdir -p /usr/local/etc/pkg/repos
  cat > /usr/local/etc/pkg/repos/alejandro-md.conf <<EOF
alejandro-md: {
  url: "$BASE/pkg",
  enabled: yes,
  signature_type: "none"
}
EOF

  echo "Updating the package catalogue"
  pkg update

  echo
  echo "Done. $BASE is configured."
  echo "    pkg install unifi-gateway"
  echo
  echo "Note: this repository is unsigned for FreeBSD. pkg cannot verify it"
  echo "with the OpenPGP key used for the deb and rpm channels."
}

# --------------------------------------------------------------- OpenWrt

setup_openwrt() {
  require_root

  # Through a temporary file, so a failed download leaves a key that is
  # already installed alone.
  TMPKEY="$(mktemp)"

  if command -v apk >/dev/null 2>&1; then
    FEED="$BASE/openwrt/apk/packages.adb"
    LIST=/etc/apk/repositories.d/customfeeds.list
    KEY=/etc/apk/keys/alejandro-md.pem

    echo "Installing the signing key"
    fetch_to "$BASE/openwrt-apk.pem" "$TMPKEY" \
      || die "Could not download $BASE/openwrt-apk.pem"
    mkdir -p /etc/apk/keys /etc/apk/repositories.d
    cat "$TMPKEY" > "$KEY"
    rm -f "$TMPKEY"
    # A firmware upgrade keeps the feed list but not the key, and apk would
    # then refuse the feed. opkg keeps its keys by itself.
    if ! grep -qxF "$KEY" /etc/sysupgrade.conf 2>/dev/null; then
      echo "$KEY" >> /etc/sysupgrade.conf
    fi

    # Earlier versions of this script added the bare directory. apk takes that
    # for an Alpine repository, finds no index in it, and fails every update.
    for f in /etc/apk/repositories "$LIST"; do
      if [ -f "$f" ]; then
        sed -i "\\|^$BASE/openwrt/apk/*\$|d" "$f"
      fi
    done
    # OpenWrt has no such file of its own, so it goes if that line was all of it.
    [ -s /etc/apk/repositories ] || rm -f /etc/apk/repositories

    if ! grep -qxF "$FEED" "$LIST" 2>/dev/null; then
      echo "$FEED" >> "$LIST"
    fi
    apk update || die "The feed is configured, but apk update failed. See above."
    echo
    echo "Done. Run: apk add unifi-gateway"
  else
    echo "Installing the signing key"
    fetch_to "$BASE/openwrt-ipk.pub" "$TMPKEY" \
      || die "Could not download $BASE/openwrt-ipk.pub"
    opkg-key add "$TMPKEY"
    rm -f "$TMPKEY"

    FEED="src/gz alejandro-md $BASE/openwrt/ipk"
    if ! grep -qF "alejandro-md" /etc/opkg/customfeeds.conf 2>/dev/null; then
      echo "$FEED" >> /etc/opkg/customfeeds.conf
    fi
    opkg update || die "The feed is configured, but opkg update failed. See above."
    echo
    echo "Done. Run: opkg install unifi-gateway"
  fi
}

# -------------------------------------------------------------- dispatch

if command -v apt-get >/dev/null 2>&1 && command -v dpkg >/dev/null 2>&1; then
  setup_apt
elif command -v rpm >/dev/null 2>&1; then
  setup_rpm
elif command -v pkg >/dev/null 2>&1 && [ "$(uname -s)" = "FreeBSD" ]; then
  setup_pkg
elif command -v opkg >/dev/null 2>&1 || command -v apk >/dev/null 2>&1; then
  setup_openwrt
else
  die "No supported package manager found (apt, dnf/yum, pkg, opkg, apk)."
fi
