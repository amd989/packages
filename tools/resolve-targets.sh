#!/bin/sh
# resolve-targets.sh <repo or ""> <tag or "">   What to publish, one JSON line per target: {name, repo, suites,
# formats, tag}, for the publisher's targets.jsonl. Run from the repository's root; needs jq and gh (GH overrides it).
#
# A project with "testing_suites" in projects/*.json (GameShell OS) publishes a GitHub pre-release there and a full
# release to its "suites". With no tag (the weekly reconciliation, or publishing every project), it gets its latest full
# release in "suites" and, when the newest pre-release is newer than that, the pre-release in "testing_suites".
# Every other project behaves as before: its tag, or "" for its latest release, into its suites.
set -eu
GH=${GH:-gh}
REQ_REPO=${1:-} REQ_TAG=${2:-}

if [ -n "$REQ_REPO" ] && ! jq -e -s --arg r "$REQ_REPO" 'any(.[]; .repo == $r)' projects/*.json >/dev/null; then
	echo "::error::$REQ_REPO is not registered in projects/. Add it there first." >&2
	exit 1
fi

jq -c -s --arg r "$REQ_REPO" '.[] | select($r == "" or .repo == $r)' projects/*.json | while read -r p; do
	repo=$(jq -r .repo <<EOF2
$p
EOF2
)
	if [ "$(jq -r '.testing_suites // [] | length' <<EOF2
$p
EOF2
)" = 0 ]; then
		jq -c --arg t "$REQ_TAG" '{name, repo, suites, formats, tag: $t}' <<EOF2
$p
EOF2
		continue
	fi
	stable() { jq -c --arg t "$1" '{name, repo, suites, formats, tag: $t}' <<EOF2
$p
EOF2
	}
	testing() { jq -c --arg t "$1" '{name: (.name + "-testing"), repo, suites: .testing_suites, formats, tag: $t}' <<EOF2
$p
EOF2
	}
	if [ -n "$REQ_TAG" ]; then
		# never guess: a build that cannot be told a pre-release must not reach the stable suite
		pre=$("$GH" release view "$REQ_TAG" -R "$repo" --json isPrerelease -q .isPrerelease) || pre=""
		case "$pre" in
			true) testing "$REQ_TAG" ;;
			false) stable "$REQ_TAG" ;;
			*) echo "::error::cannot tell whether $repo $REQ_TAG is a pre-release; nothing published for it." >&2; exit 1 ;;
		esac
		continue
	fi
	# the reconciliation goes on for the other projects when this one's releases cannot be read, as for one with none
	if ! list=$("$GH" release list -R "$repo" --limit 20 --json tagName,isPrerelease,publishedAt); then
		echo "::warning::cannot list the releases of $repo; it is left as it is this time." >&2
		continue
	fi
	full=$(jq -r '[.[] | select(.isPrerelease | not)] | sort_by(.publishedAt) | last | .tagName // ""' <<EOF2
$list
EOF2
)
	pre=$(jq -r --arg f "$full" '([.[] | select(.tagName == $f)] | first | .publishedAt // "") as $after
		| [.[] | select(.isPrerelease and .publishedAt > $after)] | sort_by(.publishedAt) | last | .tagName // ""' <<EOF2
$list
EOF2
)
	[ -z "$full" ] || stable "$full"
	[ -z "$pre" ] || testing "$pre"
done
