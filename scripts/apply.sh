#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0
#
# Clones linux-stable at the pinned tag and applies the PVM series on top.
#
# usage: scripts/apply.sh [dir]        (default dir: ./linux)
set -euo pipefail

HERE=$(cd "$(dirname "$0")/.." && pwd)
KVER=6.18.68
LINUX_REPO=${LINUX_REPO:-https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git}
# The tree object after the whole series, so a bad apply cannot go unnoticed.
EXPECTED_TREE=87c39e45e90d44747b351d4d4532c3902ceb34c5
DIR=${1:-linux}

if [ -e "$DIR" ]; then
	echo "$DIR exists, refusing to overwrite it" >&2
	exit 1
fi

git clone --depth 1 --branch "v$KVER" "$LINUX_REPO" "$DIR"
cd "$DIR"
export GIT_COMMITTER_NAME=${GIT_COMMITTER_NAME:-pvm-linux}
export GIT_COMMITTER_EMAIL=${GIT_COMMITTER_EMAIL:-pvm-linux@localhost}
git am --quiet "$HERE"/patches/"$KVER"/*.patch

tree=$(git rev-parse 'HEAD^{tree}')
if [ "$tree" != "$EXPECTED_TREE" ]; then
	echo "tree $tree, expected $EXPECTED_TREE" >&2
	exit 1
fi
echo "PVM series applied on v$KVER in $DIR (tree $tree)"
