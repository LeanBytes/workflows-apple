#!/usr/bin/env bash
# Fetches the caller repo's submodules with SUBMODULES_TOKEN, for a submodule
# the job's github.token cannot read: a private repository of another owner
# (MacPacker's test archives). The checkout before this step leaves the
# submodules out only when the token is set. Without it this does nothing, and
# the checkout fetched them with github.token, as it always has.
#
# The token reaches git through this process's environment only, never a
# config file: the app's own code runs later in the job (the pre-build script,
# Tuist, SwiftPM plugins). git passes environment config on to the clone and
# fetch it runs in each submodule. The github.token that actions/checkout keeps
# in the superproject's config stays there for later steps, and a submodule's
# git never reads that file, so each request carries one Authorization header.
# Actions masks the token in the log, but not its base64, hence the add-mask.
#
# The commands are the ones actions/checkout runs for `submodules: true`, not
# recursive and one commit deep, plus --checkout: it also fetches a submodule
# that .gitmodules marks `update = none`. The checkout skips such a submodule,
# so an app marks its private one that way and a fork PR, which gets no
# secrets, still compiles.
set -euo pipefail
if [ -z "${SUBMODULES_TOKEN:-}" ]; then
  echo "No SUBMODULES_TOKEN, so the checkout fetched any submodules with github.token."
  exit 0
fi
auth="$(printf 'x-access-token:%s' "$SUBMODULES_TOKEN" | base64 | tr -d '\n')"
echo "::add-mask::$auth"
export GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0='http.https://github.com/.extraheader' \
  GIT_CONFIG_VALUE_0="AUTHORIZATION: basic $auth"
git submodule sync
git submodule update --init --force --depth=1 --checkout
