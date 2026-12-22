#!/bin/sh
# test-resolve-targets.sh   Checks tools/resolve-targets.sh against a pretend gh. Run from the repository's root.
set -u
HERE=$(cd "$(dirname "$0")/.." && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
cat > "$T/gh" <<'GH'
#!/bin/sh
# gh release view <tag> -R <repo> --json isPrerelease -q .isPrerelease | gh release list -R <repo> ... --json ...
case "$1 $2" in
	"release view") cat "$FAKE/view-$3" ;;
	"release list") cat "$FAKE/list" ;;
esac
GH
chmod +x "$T/gh"
export GH="$T/gh" FAKE="$T"
failed=0
check() {	# check <name> <expected jq -c output of the run, one per line> <args...>
	name=$1 want=$2; shift 2
	got=$(cd "$HERE" && sh tools/resolve-targets.sh "$@" 2>/dev/null | jq -c '{name, suites, tag}')
	if [ "$got" = "$want" ]; then echo "ok - $name"; else echo "not ok - $name"; echo "  want: $want"; echo "  got:  $got"; failed=1; fi
}
echo true > "$T/view-b7"; echo false > "$T/view-b8"
check "another project's pre-release keeps its suites" \
	'{"name":"infrafi","suites":["bookworm","trixie","stable"],"tag":"v1"}' amd989/InfraFi v1
check "a gameshell pre-release goes to testing" '{"name":"gameshell-os-testing","suites":["gameshell-testing"],"tag":"b7"}' amd989/GameShell-OS b7
check "a gameshell release goes to stable" '{"name":"gameshell-os","suites":["gameshell"],"tag":"b8"}' amd989/GameShell-OS b8
echo '[{"tagName":"b7","isPrerelease":true,"publishedAt":"2026-12-22T10:00:00Z"},{"tagName":"b5","isPrerelease":false,"publishedAt":"2026-12-21T10:00:00Z"}]' > "$T/list"
check "reconcile keeps the newer pre-release in testing" '{"name":"gameshell-os","suites":["gameshell"],"tag":"b5"}
{"name":"gameshell-os-testing","suites":["gameshell-testing"],"tag":"b7"}' amd989/GameShell-OS ""
echo '[{"tagName":"b7","isPrerelease":false,"publishedAt":"2026-12-22T10:00:00Z"},{"tagName":"b5","isPrerelease":true,"publishedAt":"2026-12-21T10:00:00Z"}]' > "$T/list"
check "reconcile with no newer pre-release publishes stable only" '{"name":"gameshell-os","suites":["gameshell"],"tag":"b7"}' amd989/GameShell-OS ""
echo '[{"tagName":"b2","isPrerelease":true,"publishedAt":"2026-12-22T10:00:00Z"}]' > "$T/list"
check "before the first promoted build only testing" '{"name":"gameshell-os-testing","suites":["gameshell-testing"],"tag":"b2"}' amd989/GameShell-OS ""
# gh failing: a named tag must never fall through to stable; the reconciliation skips the project and goes on
cat > "$T/gh-broken" <<'GH'
#!/bin/sh
echo "HTTP 502" >&2
exit 1
GH
chmod +x "$T/gh-broken"
if (cd "$HERE" && GH="$T/gh-broken" sh tools/resolve-targets.sh amd989/GameShell-OS b9 >"$T/out" 2>/dev/null); then
	echo "not ok - a failed lookup of a tag publishes nothing"; failed=1
elif [ -s "$T/out" ]; then echo "not ok - a failed lookup of a tag publishes nothing"; failed=1
else echo "ok - a failed lookup of a tag publishes nothing"; fi
got=$(cd "$HERE" && GH="$T/gh-broken" sh tools/resolve-targets.sh "" "" 2>/dev/null | jq -r .name | sort | tr '\n' ' ')
case "$got" in
	*gameshell*) echo "not ok - reconcile skips a project whose releases cannot be read"; failed=1 ;;
	*infrafi*) echo "ok - reconcile skips a project whose releases cannot be read" ;;
	*) echo "not ok - reconcile skips a project whose releases cannot be read ($got)"; failed=1 ;;
esac
if (cd "$HERE" && sh tools/resolve-targets.sh someone/else "" >/dev/null 2>&1); then echo "not ok - an unregistered repo is refused"; failed=1
else echo "ok - an unregistered repo is refused"; fi
exit $failed
