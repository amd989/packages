#!/usr/bin/env bash
#
# Downloads files the way a client does and compares them with what this run
# published. The upload can be right while Cloudflare still serves an older
# copy from its cache, and then dnf and opkg reject the download.
#
# It has to be a plain GET: HEAD is answered from the bucket and looks fine.
# It sees only the Cloudflare location nearest to the runner.
#
# usage: check-published.sh <base-url>   with "<local file> <url path>" lines
#        on stdin. Exits 1 if any of them differs.

set -euo pipefail

BASE="${1:?usage: check-published.sh <base-url>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

check_one() {
  local file="$1" url="$BASE/$2" got state
  got="$(mktemp -p "$WORK")"
  if ! curl -fsS --retry 3 --max-time 300 -D "$got.headers" -o "$got" "$url" 2>"$got.err"; then
    echo "::error::$url could not be downloaded: $(head -1 "$got.err")"
    return 1
  fi
  if ! cmp -s "$file" "$got"; then
    state="$(tr -d '\r' < "$got.headers" | grep -iE '^(cf-cache-status|age|last-modified):' | paste -sd ' ' -)"
    echo "::error::$url is not the file that was just published ($state). Purge this URL in Cloudflare."
    return 1
  fi
  rm -f "$got" "$got.headers" "$got.err"
}
export -f check_one
export BASE WORK

cat > "$WORK/list"
# xargs exits 123 when any check failed.
if ! xargs -r -P 8 -L 1 bash -c 'check_one "$1" "$2"' _ < "$WORK/list"; then
  exit 1
fi
echo "$(wc -l < "$WORK/list") published file(s) match."
