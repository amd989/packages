#!/usr/bin/env bash
#
# Tells whether two builds of one package would install the same thing.
#
# Building a package twice gives different bytes: the build time is in it,
# and an rpm signature carries the signing time. That is not a change worth a
# new version, so this compares what the package holds instead: files with
# their modes, scripts and dependencies.
#
# usage: same-content.sh <package> <package>     (both .rpm, or both .deb)

set -euo pipefail

A="${1:?usage: same-content.sh <package> <package>}"
B="${2:?usage: same-content.sh <package> <package>}"

describe_rpm() {
  rpm -qp --nosignature --qf \
    '[%{FILENAMES} %{FILEMODES} %{FILEFLAGS} %{FILEDIGESTS}\n]%{SUMMARY}\n%{DESCRIPTION}\n' "$1"
  rpm -qp --nosignature --scripts "$1"
  # rpmlib() lines state what the rpmbuild that made it needs.
  rpm -qp --nosignature --requires "$1" | grep -v '^rpmlib(' || true
}

describe_deb() {
  local dir
  dir="$(mktemp -d)"
  dpkg-deb -R "$1" "$dir"
  (cd "$dir" && find . -type f -printf '%m %p\n' | sort && find . -type f | sort | xargs -d '\n' sha256sum)
  rm -rf "$dir"
}

case "$A" in
  *.rpm) describe=describe_rpm ;;
  *.deb) describe=describe_deb ;;
  *) echo "same-content: neither .rpm nor .deb: $A" >&2; exit 2 ;;
esac

a="$($describe "$A")"
b="$($describe "$B")"
[ "$a" = "$b" ]
