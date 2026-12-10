#!/usr/bin/env bash
#
# Fast-forward mirrors: repos that track an upstream but are not GitHub forks,
# so the ref API cannot move them and the commits have to be pushed.
#
# Mirrors may be private and this repo is public: never print a mirror's name.
#
# Environment:
#   MIRRORS   space-separated "repo=owner/upstream:branch"
#   ORG       organisation the mirrors live in        (default: agam-robotics)
#   DRY_RUN   "true" to report without writing        (default: false)

set -euo pipefail

ORG="${ORG:-agam-robotics}"
DRY_RUN="${DRY_RUN:-false}"

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
err="$work/err"

# gh hands GH_TOKEN to git, so the token never lands in a remote URL. The empty
# extraheader drops the one actions/checkout stores, which would override it.
git_auth() {
    git -c http.https://github.com/.extraheader= \
        -c credential.helper= -c 'credential.helper=!gh auth git-credential' "$@"
}

head_of() {
    local out
    out=$(git_auth ls-remote "$1" "refs/heads/$2" 2>"$err") || return 1
    printf '%s' "${out%%[[:space:]]*}"
}

fail() {
    sed "s|$name|mirror-$n|g" "$err" >&2
    echo "::error::mirror $n: $1"
    failed=$((failed + 1))
}

n=0 failed=0

for entry in ${MIRRORS:-}; do
    n=$((n + 1))
    name=${entry%%=*}
    spec=${entry#*=}
    parent=${spec%:*}
    branch=${spec##*:}
    if [ -n "${GITHUB_ACTIONS:-}" ]; then echo "::add-mask::$name"; fi

    up_url="https://github.com/$parent.git"
    url="https://github.com/$ORG/$name.git"

    up=$(head_of "$up_url" "$branch") && [ -n "$up" ] || { fail "cannot read upstream"; continue; }
    cur=$(head_of "$url" "$branch") || { fail "cannot read mirror"; continue; }
    short=$(printf '%s' "$up" | cut -c1-7)

    if [ "$cur" = "$up" ]; then
        echo "ok    mirror $n ($branch) already at $short"
        continue
    fi
    if [ "$DRY_RUN" = "true" ]; then
        echo "would  mirror $n ($branch) -> $short"
        continue
    fi

    git_auth clone -q --bare --single-branch --no-tags --branch "$branch" "$up_url" "$work/$n" 2>"$err" ||
        { fail "cannot clone upstream"; continue; }

    # Never forced: a diverged mirror is refused and left alone.
    if git_auth -C "$work/$n" push -q "$url" "refs/heads/$branch:refs/heads/$branch" 2>"$err"; then
        echo "sync  mirror $n ($branch) -> $short"
    elif grep -qE 'non-fast-forward|fetch first' "$err"; then
        echo "::warning::mirror $n has diverged from $parent:$branch — left alone"
    else
        fail "push failed"
    fi
done

[ "$n" -gt 0 ] || echo "::warning::no mirrors configured"
echo "mirrors=$n failed=$failed"
[ "$failed" -eq 0 ]
