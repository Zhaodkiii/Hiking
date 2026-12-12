#!/bin/sh
# Restore absent checkouts only. Never reset an existing working tree.
set -eu
cd "$(dirname "$0")"
export GIT_LFS_SKIP_SMUDGE=1
while read -r repo sha; do
    name=${repo##*/}
    if [ -e "$name" ]; then
        if [ -d "$name/.git" ] && [ "$(git -C "$name" rev-parse HEAD)" = "$sha" ]; then
            printf '已存在 %s\n' "$name"
        else
            printf '原目录保持不变，请核对版本 %s\n' "$name" >&2
        fi
        continue
    fi
    work=$(mktemp -d "./.fetch-XXXXXX")
    git -C "$work" init -q
    git -C "$work" remote add origin "https://github.com/$repo.git"
    git -C "$work" fetch --depth=1 --no-tags origin "$sha"
    git -C "$work" checkout -q --detach "$sha"
    mv "$work" "$name"
done < revisions.txt
