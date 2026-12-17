#!/usr/bin/env bash
# Offline tests for the shared scripts and workflows — no network, no signing.
# products.py: git is stubbed via GIT_TAGS / ASSUME_CHANGED, the timestamp via
# BUILD_NUMBER; the change checks also run against real throwaway git repos.
# Run from anywhere:  bash tests/run.sh   (needs python3, git, openssl, yq)
set -uo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PY="$ROOT/.github/scripts/products.py"
FX="$ROOT/tests/fixtures"
MULTI="$FX/multi-independent/Config/products"
SINGLE="$FX/single/Config/products"
MIXED="$FX/mixed/Config/products"
DUAL="$FX/dual-bare/Config/products"
UNIVERSAL="$FX/universal/Config/products"
ADHOC="$FX/adhoc/Config/products"
RETIRED="$FX/retired/Config/products"
W="$ROOT/.github/workflows"
FAIL=0

CAP()  { OUT=$(env "$@" 2>/tmp/pd.err); RC=$?; }
pass() { echo "  ok  : $*"; }
bad()  { echo "  FAIL: $*"; echo "    rc=$RC"; echo "    stdout: $OUT"; echo "    stderr: $(cat /tmp/pd.err)"; FAIL=1; }
line() { grep -qxF "$2" <<<"$OUT" && pass "$1" || bad "$1 — missing line: $2"; }
jok()  { python3 - "$OUT" "$2" <<'PY' && pass "$1" || bad "$1"
import json, sys
o = dict(l.split("=", 1) for l in sys.argv[1].splitlines() if "=" in l)
L = lambda k="legs": {x["leg"]: x for x in json.loads(o[k])}
P = lambda: {x["id"]: x for x in json.loads(o["products"])}
exec(sys.argv[2])
PY
}
err()  { grep -qF "$2" /tmp/pd.err && [ $RC -ne 0 ] && pass "$1" || bad "$1 — expected exit≠0 and: $2"; }

echo "== discover (multi-independent: a Mac app on two channels + an iPhone app) =="
CAP PRODUCTS_DIR="$MULTI" python3 "$PY" discover
[ $RC -eq 0 ] && pass "exit 0" || bad "discover exit"
line "ids sorted glob" "ids=companion main"
jok "one leg per platform and channel" \
  'assert sorted(L()) == ["companion-ios-app-store", "main-macos-app-store", "main-macos-direct"], L()'
jok "each leg lands in its callee's subset" \
  'assert list(L("ios-legs")) == ["companion-ios-app-store"]; assert list(L("mac-store-legs")) == ["main-macos-app-store"]; assert list(L("mac-direct-legs")) == ["main-macos-direct"]'
line "has-ios" "has-ios=true"
line "has-mac-store" "has-mac-store=true"
line "has-mac-direct" "has-mac-direct=true"
jok "a leg carries how it is built and signed" \
  'l = L()["companion-ios-app-store"]; assert (l["destination"], l["profile-type"], l["export-method"]) == ("generic/platform=iOS", "IOS_APP_STORE", "app-store-connect"), l; d = L()["main-macos-direct"]; assert (d["destination"], d["profile-type"], d["export-method"]) == ("generic/platform=macOS", "MAC_APP_DIRECT", "developer-id"), d'
jok "internal keys never reach the workflows" \
  'assert all(not k.startswith("_") for l in json.loads(o["legs"]) for k in l)'
jok "test defaults: first product (companion) is iPhone-only → Simulator" \
  'assert o["test-scheme"] == "Companion" and o["test-destination"].startswith("platform=iOS Simulator"), o'

echo "== plan: companion released (idle), main mid-dev, no betas yet =="
CAP PRODUCTS_DIR="$MULTI" GIT_TAGS="companion-v1.3.0" BUILD_NUMBER="260704000000" python3 "$PY" plan
[ $RC -eq 0 ] && pass "exit 0" || bad "plan exit"
jok "only main → beta.1 (idle companion skipped)" \
  'p = P(); assert list(p) == ["main"], p; assert p["main"]["release-tag"] == "main-v2.14.0-beta.1"; assert o["build-number"] == "260704000000"'
jok "the Direct leg carries the beta version, the App Store leg the bare one" \
  'l = L(); assert l["main-macos-direct"]["marketing"] == "2.14.0-beta.1", l; assert l["main-macos-app-store"]["marketing"] == "2.14.0"; assert l["main-macos-direct"]["artifact-label"] == "v2.14.0-beta.1"'
line "no iPhone leg builds" "has-ios=false"

echo "== plan: nothing released, no tags, no successful run yet → both build =="
CAP PRODUCTS_DIR="$MULTI" GIT_TAGS="" BUILD_NUMBER="x" python3 "$PY" plan
jok "both build; the store-only product gets no tag" \
  'p = P(); assert sorted(p) == ["companion", "main"], p; assert p["companion"]["release-tag"] == "", p; assert o["has-any"] == "true"'
grep -q "no earlier successful run to compare against" /tmp/pd.err && pass "says why the store-only product builds" \
  || bad "a store-only product built without SINCE must say why"

echo "== plan: push 2 — only main changed =="
CAP PRODUCTS_DIR="$MULTI" GIT_TAGS="main-v2.14.0-beta.1" ASSUME_CHANGED="main" BUILD_NUMBER="x" python3 "$PY" plan
jok "only main → beta.2; companion unchanged → skipped" \
  'p = P(); assert list(p) == ["main"], p; assert p["main"]["release-tag"] == "main-v2.14.0-beta.2"'

echo "== plan: main released → only companion builds =="
CAP PRODUCTS_DIR="$MULTI" GIT_TAGS="main-v2.14.0" BUILD_NUMBER="x" python3 "$PY" plan
jok "only companion, untagged" \
  'p = P(); assert list(p) == ["companion"], p; assert list(L()) == ["companion-ios-app-store"]'

echo "== force: ASSUME_CHANGED overrides \"nothing changed\", not \"already shipped\" =="
# Backs the orchestrator's force checkbox. `*` = every product; a list names
# them. Empty MUST count as unset, or the off position of the switch would
# silently stop every build on every normal push (#25).
CAP PRODUCTS_DIR="$MULTI" GIT_TAGS="main-v2.14.0-beta.1" ASSUME_CHANGED="*" BUILD_NUMBER="x" python3 "$PY" plan
jok "'*' forces every product despite no change" \
  'assert sorted(P()) == ["companion", "main"], P()'

# Empty must behave EXACTLY like unset, whatever git then says — that is the
# invariant, and it holds without depending on this repo's tag state.
E=$(PRODUCTS_DIR="$MULTI" GIT_TAGS="main-v2.14.0-beta.1" ASSUME_CHANGED="" BUILD_NUMBER="x" python3 "$PY" plan 2>/dev/null)
U=$(PRODUCTS_DIR="$MULTI" GIT_TAGS="main-v2.14.0-beta.1"                     BUILD_NUMBER="x" python3 "$PY" plan 2>/dev/null)
[ "$E" = "$U" ] && pass "empty ASSUME_CHANGED behaves exactly like unset" \
  || { echo "  FAIL: ASSUME_CHANGED='' differs from unset — the off position of force"; FAIL=1; }

CAP PRODUCTS_DIR="$MULTI" GIT_TAGS="main-v2.14.0 companion-v1.3.0" ASSUME_CHANGED="*" BUILD_NUMBER="x" python3 "$PY" plan
jok "a released version is NOT forced — gate (a) still stands" \
  'assert o["has-any"] == "false", o'
grep -q "force was set, but" /tmp/pd.err \
  && pass "forcing a released version warns loudly instead of going quietly green" \
  || { echo "  FAIL: forcing an already-released version must ::warning::, not ::notice::"; FAIL=1; }

# The wiring: `*` when the box is ticked, "" when it is not — never a value that
# products.py would read as "nothing changed". And the commit of the last
# successful run, which a product without a Direct leg compares against: the
# push's own `before` would lose the changes of a failed run, a [skip ci] push,
# or a queued run GitHub cancelled for a newer one.
DWF="$W/distribute.yml"
grep -q "^      force:" "$DWF" && pass "distribute.yml declares force" \
  || { echo "  FAIL: distribute.yml has no force input"; FAIL=1; }
grep -qF "ASSUME_CHANGED: \${{ inputs.force && '*' || '' }}" "$DWF" \
  && pass "force wires to ASSUME_CHANGED ('*' on, '' off)" \
  || { echo "  FAIL: distribute.yml must set ASSUME_CHANGED from force"; FAIL=1; }
grep -qF 'SINCE: ${{ steps.since.outputs.since }}' "$DWF" \
  && grep -qF 'actions/workflows/$wf/runs?branch=main&status=success' "$DWF" \
  && pass "plan compares against the last successful run on main" \
  || { echo "  FAIL: distribute.yml must pass the last successful run's head to products.py plan as SINCE"; FAIL=1; }
# The example shell grants it in its job; the wiring check below holds it to that.
grep -qE '^  actions: read' "$DWF" && pass "distribute.yml asks for actions: read" \
  || { echo "  FAIL: $DWF must ask for 'actions: read' — without it the runs list answers 403"; FAIL=1; }
grep -rqE "CHANGED_PRODUCTS|force-beta|plan-beta" "$ROOT/.github" \
  && { echo "  FAIL: a retired name (CHANGED_PRODUCTS / force-beta / plan-beta) is still referenced"; FAIL=1; } \
  || pass "no stale CHANGED_PRODUCTS / force-beta / plan-beta references"

echo "== plan-release =="
CAP PRODUCTS_DIR="$MULTI" TAG="main-v2.14.0" BUILD_NUMBER="x" python3 "$PY" plan-release
[ $RC -eq 0 ] && pass "main release exit 0" || bad "main release exit"
line "target-id=main" "target-id=main"
line "version=2.14.0" "version=2.14.0"
jok "the Direct and App Store legs build together, with the bare version and for the App Store" \
  'l = L(); assert sorted(l) == ["main-macos-app-store", "main-macos-direct"], l; assert {x["marketing"] for x in l.values()} == {"2.14.0"}, l; assert not any(x.get("internal-only") for x in l.values()), l; assert o["has-mac-store"] == "true" and o["has-mac-direct"] == "true"'
line "both share one build number" "build-number=x"

CAP PRODUCTS_DIR="$MULTI" TAG="companion-v1.3.0" BUILD_NUMBER="x" python3 "$PY" plan-release
[ $RC -eq 0 ] && pass "companion (store-only) release exit 0" || bad "companion release exit"
jok "the tag is the release for a store-only product too: its App Store leg builds, with the bare version" \
  'assert list(L()) == ["companion-ios-app-store"], L(); assert L()["companion-ios-app-store"]["marketing"] == "1.3.0"; assert o["has-mac-direct"] == "false" and o["has-ios"] == "true"'

for T in "main-v9.9.9" "v2.14.0" "bogus-v1.0.0" "main-v2.14.0-beta.1" "main-v2.14.0-alpha.1"; do
  CAP PRODUCTS_DIR="$MULTI" TAG="$T" python3 "$PY" plan-release
  [ $RC -ne 0 ] && pass "reject '$T'" || bad "'$T' should fail (rc=$RC)"
done

echo "== single-product fixture =="
CAP PRODUCTS_DIR="$SINGLE" python3 "$PY" discover
line "single ids" "ids=app"
CAP PRODUCTS_DIR="$SINGLE" GIT_TAGS="" BUILD_NUMBER="x" python3 "$PY" plan
jok "app → beta.1" 'assert P()["app"]["release-tag"] == "app-v1.0.0-beta.1"'
CAP PRODUCTS_DIR="$SINGLE" TAG="app-v1.0.0" BUILD_NUMBER="x" python3 "$PY" plan-release
line "app release target" "target-id=app"

echo "== mixed: primary (empty id → bare v*) + prefixed pro, both at root =="
CAP PRODUCTS_DIR="$MIXED" python3 "$PY" discover
line "mixed ids (keys from filenames)" "ids=base pro"
CAP PRODUCTS_DIR="$MIXED" GIT_TAGS="" BUILD_NUMBER="x" python3 "$PY" plan
jok "base → bare v1.0.0-beta.1; pro → pro-v2.0.0-beta.1" \
  'p = P(); assert p["base"]["release-tag"] == "v1.0.0-beta.1", p; assert p["pro"]["release-tag"] == "pro-v2.0.0-beta.1", p'
jok "direct settings: changelog-filename and appcast-filename default vs override" \
  'l = L(); assert l["base-macos-direct"]["changelog-filename"] == "Changelog.json"; assert l["pro-macos-direct"]["changelog-filename"] == "Changelog-pro.json"; assert l["pro-macos-direct"]["appcast-filename"] == "appcast-pro.xml"; assert l["base-macos-direct"]["appcast"] is True'
jok "a leg names its own certificate; the other legs keep the team's" \
  'l = L(); assert l["base-macos-direct"]["cert-secret"] == "DEVELOPER_ID_P12_ALT_BASE64"; assert l["base-macos-direct"]["cert-password-secret"] == "DEVELOPER_ID_PASSWORD_ALT"; assert l["pro-macos-direct"]["cert-secret"] == ""; assert l["base-macos-app-store"]["cert-secret"] == ""'
jok "a leg in another team takes that team's key and states the team; the others keep the default" \
  'l = L(); assert (l["base-macos-direct"]["asc-key"], l["base-macos-direct"]["team"]) == ("alt", "ABCDE12345"), l; assert (l["base-macos-app-store"]["asc-key"], l["base-macos-app-store"]["team"]) == ("", ""), l; assert l["pro-macos-direct"]["asc-key"] == "" and l["pro-macos-direct"]["team"] == ""'
jok "the leg's scheme overrides the product's; distribute false is carried" \
  'l = L(); assert l["base-macos-app-store"]["scheme"] == "FileFillet_Store"; assert l["base-macos-app-store"]["distribute"] is False; assert l["pro-macos-app-store"]["distribute"] is True'
CAP PRODUCTS_DIR="$MIXED" TAG="v1.0.0" BUILD_NUMBER="x" python3 "$PY" plan-release
line "bare tag → primary" "target-id=base"
CAP PRODUCTS_DIR="$MIXED" TAG="pro-v2.0.0" BUILD_NUMBER="x" python3 "$PY" plan-release
line "prefixed tag → pro" "target-id=pro"
CAP PRODUCTS_DIR="$MIXED" GIT_TAGS="v1.0.0" BUILD_NUMBER="x" python3 "$PY" plan
jok "base released (bare v1.0.0) → idle; only pro builds" \
  'assert list(P()) == ["pro"], P()'

echo "== universal: one product, iPhone + Mac, both App Store =="
CAP PRODUCTS_DIR="$UNIVERSAL" ASSUME_CHANGED="*" BUILD_NUMBER="7" python3 "$PY" plan
jok "both legs, one version, no tag; the Mac leg uses its own scheme" \
  'l = L(); assert sorted(l) == ["game-ios-app-store", "game-macos-app-store"], l; assert {x["marketing"] for x in l.values()} == {"1.0.0"}; assert l["game-macos-app-store"]["scheme"] == "GameMac"; assert l["game-ios-app-store"]["bundle-id"] == l["game-macos-app-store"]["bundle-id"]; assert P()["game"]["release-tag"] == ""'
jok "tests default to ONE leg: the Mac scheme on the Mac, never the iPhone scheme on the Mac" \
  'assert (o["test-scheme"], o["test-destination"]) == ("GameMac", "platform=macOS"), o'

echo "== ad hoc: an iPhone product for registered devices =="
CAP PRODUCTS_DIR="$ADHOC" ASSUME_CHANGED="*" BUILD_NUMBER="7" python3 "$PY" plan
jok "Ad Hoc profile and export method; distributes by default" \
  'l = L()["family-ios-ad-hoc"]; assert (l["profile-type"], l["export-method"], l["distribute"]) == ("IOS_APP_ADHOC", "release-testing", True), l'

echo "== validation: two empty-id products → hard error =="
CAP PRODUCTS_DIR="$DUAL" python3 "$PY" discover
err "dual-bare rejected" "at most one product may omit"

echo "== validation: a v0.5 / workflows-ios product file names every replacement =="
CAP PRODUCTS_DIR="$RETIRED" python3 "$PY" discover
err "build-app-store → platforms"      "'build-app-store' was retired in v0.6 — use \"platforms\""
err "scheme-store → the leg's scheme"  "'scheme-store' was retired in v0.6 — use \"scheme\" on the app-store leg"
err "has-finder → nothing to do"       "'has-finder' was retired in v0.6 — delete it: every extension is signed with the profile for its own bundle ID"
err "devid-profile-secret → nothing"   "'devid-profile-secret' was retired in v0.6 — delete it: profiles come from App Store Connect"
err "s3-subpath → the direct leg"      "'s3-subpath' was retired in v0.6 — move it onto the direct leg"
err "channel (workflows-ios) → platforms" "'channel' was retired in v0.6"
err "profile-secret (workflows-ios) → nothing" "'profile-secret' was retired in v0.6"

echo "== validation: malformed legs =="
# $1 = the "platforms" JSON; prints the product dir.
mkprod() {
  local d; d=$(mktemp -d)
  cat > "$d/x.json" <<JSON
{ "id": "x", "scheme": "X", "bundle-id": "com.example.x", $2
  "platforms": $1,
  "changelog": { "versions": [ { "version": "1.0.0", "items": [] } ] } }
JSON
  echo "$d"
}
chk_invalid() { # 1=name 2=platforms 3=expected message [4=extra top-level keys]
  local d; d=$(mkprod "$2" "${4:-}")
  CAP PRODUCTS_DIR="$d" python3 "$PY" discover
  err "$1" "$3"
  rm -rf "$d"
}
chk_invalid "visionOS is designed in, not yet supported" '{"visionos": {"app-store": {}}}' "platform 'visionos' is not supported yet"
chk_invalid "unknown platform"                       '{"watch": {"app-store": {}}}' "unknown platform 'watch'"
chk_invalid "Apple TV has no Ad Hoc channel"         '{"tvos": {"ad-hoc": {}}}' "tvos ships through app-store, not 'ad-hoc'"
chk_invalid "Ad Hoc is not a Mac channel"            '{"macos": {"ad-hoc": {}}}' "macos ships through app-store or direct, not 'ad-hoc'"
chk_invalid "Direct is not an iPhone channel"        '{"ios": {"direct": {}}}' "ios ships through app-store or ad-hoc, not 'direct'"
chk_invalid "a platform without a channel"           '{"ios": {}}' "platforms.ios names no channel"
chk_invalid "a leg must be an object"                '{"ios": {"app-store": true}}' "must be an object"
chk_invalid "Direct always publishes"                '{"macos": {"direct": {"distribute": false}}}' "a direct leg always publishes"
chk_invalid "S3/Sparkle settings only on Direct"     '{"ios": {"app-store": {"appcast": true}}}' "'appcast' belongs on a direct leg"
chk_invalid "typo in a leg key"                      '{"ios": {"app-store": {"shceme": "X"}}}' "unknown key 'shceme'"
chk_invalid "Direct needs the .app's name"           '{"macos": {"direct": {}}}' "no 'product-name' on the product or the leg"
chk_invalid "asc-key names the ALT key or nothing"   '{"ios": {"app-store": {"asc-key": "legacy"}}}' "'asc-key' is \"alt\" (the ASC_*_ALT secrets) or absent, not 'legacy'"
chk_invalid "team is an Apple team ID"               '{"ios": {"app-store": {"team": "LeanBytes"}}}' "'team' is a 10-character Apple team ID"
chk_invalid "team on the product would check nothing" '{"ios": {"app-store": {}}}' "'team' belongs on the leg that signs in that team" '"team": "ABCDE12345",'
chk_invalid "asc-key on the product would switch nothing" '{"ios": {"app-store": {}}}' "'asc-key' belongs on the leg" '"asc-key": "alt",'
chk_invalid "only a direct leg signs without a profile" '{"ios": {"app-store": {"profile": false}}}' "'profile' belongs on a direct leg; App Store and Ad Hoc builds always need a profile"
chk_invalid "a Mac App Store leg needs its profile too" '{"macos": {"app-store": {"profile": false}}}' "'profile' belongs on a direct leg"
chk_invalid "no profile, so the leg names its team" '{"macos": {"direct": {"profile": false}}}' '"profile": false needs "team"' '"product-name": "X",'
d=$(mktemp -d); printf '{"id":"x","scheme":"X","bundle-id":"b","changelog":{"versions":[{"version":"1.0.0"}]}}' > "$d/x.json"
CAP PRODUCTS_DIR="$d" python3 "$PY" discover
err "no platforms block" "'platforms' is missing"
rm -rf "$d"

echo "== a direct leg without a profile (#43) =="
# An app that keeps an old team's certificate after its App ID moved can't get a
# profile from either team, and needs none if its entitlements are all
# com.apple.security.* (profiles.py checks that at export; see its selftest).
d=$(mkprod '{"macos": {"direct": {"profile": false, "team": "ABCDE12345"}, "app-store": {}}}' '"product-name": "X",')
CAP PRODUCTS_DIR="$d" python3 "$PY" discover
jok "the direct leg carries profile false and its team; every other leg keeps a profile" \
  'l = L(); assert (l["x-macos-direct"]["profile"], l["x-macos-direct"]["team"]) == (False, "ABCDE12345"), l; assert l["x-macos-app-store"]["profile"] is True, l'
rm -rf "$d"
CAP PRODUCTS_DIR="$MULTI" python3 "$PY" discover
jok "a leg without the key signs with a profile, as before" 'assert all(x["profile"] is True for x in L().values()), L()'

echo "== plan-release: what a release tag builds =="
d=$(mkprod '{"ios": {"app-store": {}, "ad-hoc": {}}, "tvos": {"app-store": {}}, "macos": {"direct": {}, "app-store": {"distribute": false}}}' '"product-name": "X",')
CAP PRODUCTS_DIR="$d" TAG="x-v1.0.0" BUILD_NUMBER="7" python3 "$PY" plan-release
jok "every App Store leg builds with the Direct leg, also one that doesn't upload; Ad Hoc doesn't" \
  'assert sorted(L()) == ["x-ios-app-store", "x-macos-app-store", "x-macos-direct", "x-tvos-app-store"], L(); assert L()["x-macos-app-store"]["distribute"] is False; assert sorted(L("ios-legs")) == ["x-ios-app-store", "x-tvos-app-store"]'
rm -rf "$d"
d=$(mkprod '{"ios": {"app-store": {}}, "macos": {"app-store": {}}}' '')
CAP PRODUCTS_DIR="$d" TAG="x-v1.0.0" BUILD_NUMBER="7" python3 "$PY" plan-release
jok "without a Direct leg, every App Store leg still builds" \
  'assert sorted(L()) == ["x-ios-app-store", "x-macos-app-store"], L()'
rm -rf "$d"
d=$(mkprod '{"ios": {"ad-hoc": {}}}' '')
CAP PRODUCTS_DIR="$d" TAG="x-v1.0.0" BUILD_NUMBER="7" python3 "$PY" plan-release
line "only Ad Hoc legs: nothing builds, they go live on every push" "has-any=false"
grep -q "nothing is built" /tmp/pd.err && pass "and says so" || bad "an Ad Hoc release must say nothing is built"
rm -rf "$d"

echo "== Apple TV: an iPhone app that also ships on Apple TV =="
d=$(mkprod '{"ios": {"app-store": {}}, "tvos": {"app-store": {"scheme": "XTV"}}}' '')
CAP PRODUCTS_DIR="$d" ASSUME_CHANGED="*" BUILD_NUMBER="7" python3 "$PY" plan
jok "the Apple TV leg archives for tvOS with a tvOS profile, through the iPhone callee" \
  't = L()["x-tvos-app-store"]; assert (t["destination"], t["profile-type"], t["export-method"], t["build"], t["scheme"]) == ("generic/platform=tvOS", "TVOS_APP_STORE", "app-store-connect", "ios", "XTV"), t'
jok "both legs build in the iPhone subset, with one bare version" \
  'assert sorted(L("ios-legs")) == ["x-ios-app-store", "x-tvos-app-store"], L("ios-legs"); assert {x["marketing"] for x in L().values()} == {"1.0.0"}; assert o["has-ios"] == "true"'
rm -rf "$d"
d=$(mkprod '{"tvos": {"app-store": {}}}' '')
CAP PRODUCTS_DIR="$d" python3 "$PY" discover
jok "an Apple TV-only product tests on the Apple TV Simulator" \
  'assert o["test-destination"] == "platform=tvOS Simulator,name=Apple TV 4K (3rd generation)", o'
rm -rf "$d"

echo "== source-paths and real git: what counts as a change =="
# Real git repos, real `git diff` — ASSUME_CHANGED is deliberately NOT set, so
# these exercise the actual diff path rather than the test stub.
# $1 = dir, $2 = the platforms JSON, $3 = the "source-paths" JSON line (empty to omit it).
mkrepo() {
  mkdir -p "$1/Config/products" "$1/Sources"
  cat > "$1/Config/products/app.json" <<JSON
{ "id": "app", "scheme": "App", "product-name": "App", "bundle-id": "com.example.App",
  "platforms": $2,
  $3
  "changelog": { "versions": [ { "version": "1.0.0",
    "items": [ { "type": "feat", "title": { "en": "x" } } ] } ] } }
JSON
  (
    set -e; cd "$1"
    git init -q . && git config user.email t@t && git config user.name t
    echo 'let a = 1' > Sources/App.swift
    git add -A && git commit -qm init && git tag app-v1.0.0-beta.1
    echo 'let a = 2' > Sources/App.swift   # code-only: product file untouched
    git add -A && git commit -qm "code only"
  ) >/dev/null 2>&1
}
plan_in() { CAP bash -c "cd '$1' && PRODUCTS_DIR='$1/Config/products' GIT_TAGS='app-v1.0.0-beta.1' SINCE='$2' BUILD_NUMBER=x python3 '$PY' plan"; }

DIRECT='{"macos": {"direct": {}}}'
STORE='{"ios": {"app-store": {}}}'
WITH=$(mktemp -d); mkrepo "$WITH" "$DIRECT" '"source-paths": ["Sources/**"],'
plan_in "$WITH" ""
jok "Direct: code-only change WITH source-paths → beta.2" \
  'p = P(); assert p["app"]["release-tag"] == "app-v1.0.0-beta.2", p'
jok "source-paths stays internal — not emitted to the workflow matrix" \
  'assert all("source-paths" not in x and "_source_paths" not in x for x in json.loads(o["legs"]))'
WITHOUT=$(mktemp -d); mkrepo "$WITHOUT" "$DIRECT" ''
plan_in "$WITHOUT" ""
line "Direct: code-only change WITHOUT source-paths → nothing builds" "has-any=false"
{ grep -q '::warning::' /tmp/pd.err && grep -q 'source-paths' /tmp/pd.err; } \
  && pass "the silent skip is a warning naming the fix" \
  || bad "expected a ::warning:: mentioning source-paths; got: $(cat /tmp/pd.err)"

# A product without a Direct leg compares against SINCE (the last successful
# run's commit), never tags.
S_WITH=$(mktemp -d); mkrepo "$S_WITH" "$STORE" '"source-paths": ["Sources/**"],'
PREV=$(git -C "$S_WITH" rev-parse HEAD~1); HEAD_=$(git -C "$S_WITH" rev-parse HEAD)
plan_in "$S_WITH" "$PREV"
jok "store-only: code-only change WITH source-paths → builds, untagged" \
  'p = P(); assert list(p) == ["app"] and p["app"]["release-tag"] == "", p'
plan_in "$S_WITH" "$HEAD_"
line "store-only: nothing of it changed since the last successful run → nothing builds" "has-any=false"
grep -q "the last successful run" /tmp/pd.err && pass "and the warning names the reference" || bad "store-only skip must name the last successful run"
plan_in "$S_WITH" "0000000000000000000000000000000000000000"
jok "store-only: an all-zero reference (a branch's first push) → builds" 'assert list(P()) == ["app"], P()'
plan_in "$S_WITH" "deadbeefdeadbeefdeadbeefdeadbeefdeadbeef"
jok "store-only: a reference git cannot resolve (force-push) → builds rather than ship nothing" 'assert list(P()) == ["app"], P()'
S_WITHOUT=$(mktemp -d); mkrepo "$S_WITHOUT" "$STORE" ''
plan_in "$S_WITHOUT" "$(git -C "$S_WITHOUT" rev-parse HEAD~1)"
line "store-only: code-only change WITHOUT source-paths → nothing builds" "has-any=false"
rm -rf "$WITH" "$WITHOUT" "$S_WITH" "$S_WITHOUT"

echo "== plan-alpha =="
CAP PRODUCTS_DIR="$MIXED" PRODUCT_ID="pro" GIT_TAGS="pro-v2.0.0-alpha.1" BUILD_NUMBER="9" python3 "$PY" plan-alpha
[ $RC -eq 0 ] && pass "exit 0" || bad "plan-alpha exit"
line "Direct product: counted from its alpha tags" "alpha-tag=pro-v2.0.0-alpha.2"
jok "every leg; only the App Store leg is internal-only; Direct carries the alpha version" \
  'l = L(); assert sorted(l) == ["pro-macos-app-store", "pro-macos-direct"], l; assert l["pro-macos-app-store"]["internal-only"] is True and l["pro-macos-direct"]["internal-only"] is False; assert l["pro-macos-direct"]["marketing"] == "2.0.0-alpha.2"; assert l["pro-macos-app-store"]["marketing"] == "2.0.0"'
CAP PRODUCTS_DIR="$UNIVERSAL" GIT_TAGS="" BUILD_NUMBER="9" python3 "$PY" plan-alpha
line "one product: product-id may stay empty" "target-id=game"
line "no Direct leg → no tag" "alpha-tag="
line "the S3/summary label carries the build number instead" "alpha-label=1.0.0-9"
CAP PRODUCTS_DIR="$MIXED" BUILD_NUMBER="9" python3 "$PY" plan-alpha
err "several products: product-id is required" "set product-id"
CAP PRODUCTS_DIR="$MIXED" PRODUCT_ID="nope" python3 "$PY" plan-alpha
err "an unknown product-id is named" "product-id 'nope' matches no product file"
CAP PRODUCTS_DIR="$MIXED" PRODUCT_ID="pro" GIT_TAGS="pro-v2.0.0" python3 "$PY" plan-alpha
err "an alpha of a released version is refused" "already released"
CAP PRODUCTS_DIR="$MIXED" PRODUCT_ID="pro" VERSION_BASE="3.0.0" GIT_TAGS="pro-v2.0.0" BUILD_NUMBER="9" python3 "$PY" plan-alpha
line "version-base starts the next version's alphas" "alpha-tag=pro-v3.0.0-alpha.1"

echo "== profiles.py: token, profile choice, install/cleanup, export options =="
python3 -I "$ROOT/.github/scripts/profiles.py" selftest >/tmp/pf.out 2>&1 \
  && pass "$(cat /tmp/pf.out)" || { echo "  FAIL: profiles.py selftest"; cat /tmp/pf.out; FAIL=1; }

echo "== classify_upload: altool outcome classification =="
# Sourced from the shipped script rather than re-implemented, so this test cannot
# drift from what the publish steps actually run.
source "$ROOT/.github/scripts/classify-upload.sh"
cls() { GOT=$(classify_upload "$2" "$3"); [ "$GOT" = "$4" ] && pass "$1" || { echo "  FAIL: $1 — got '$GOT', want '$4'"; FAIL=1; }; }

cls "clean success → accepted" 0 \
  "UPLOAD SUCCEEDED with no errors
No errors uploading archive at './App.pkg'." accepted
cls "exit 0, quiet output → accepted" 0 "Uploading... done" accepted
# Verbatim from the FrameBison run that reported green while the upload failed.
cls "build-number collision (-19232) → failed" 31 \
  "ERROR: [ContentDelivery.Uploader.7814C25280] The provided entity includes an attribute with a value that has already been used (-19232) The bundle version must be higher than the previously uploaded version: '1'.
ERROR: [altool.main] ExitFailure (31)" failed
cls "true redundant upload (ITMS-90189) → already-present" 31 \
  "ERROR: [altool] Redundant Binary Upload. There already exists a binary upload with build version '42' (ITMS-90189)" already-present
cls "opaque altool error → failed" 1 "ERROR: [altool.main] network unreachable" failed

echo
echo "== wiring: every call passes what its callee declares =="
# actionlint cannot see across `uses:`, so a misspelt or missing input only
# fails at run time — in an app repo. Checked here for every orchestrator and
# every example shell.
if ! command -v yq >/dev/null; then
  echo "  FAIL: yq is needed for the wiring check (brew install yq)"; FAIL=1
else
  python3 - "$ROOT" <<'PYW' || FAIL=1
import glob, json, os, re, subprocess, sys
root = sys.argv[1]
def load(p):
    return json.loads(subprocess.run(["yq", "-o=json", ".", p], capture_output=True, text=True, check=True).stdout)
wf = {os.path.basename(p): load(p) for p in glob.glob(f"{root}/.github/workflows/*.yml")}
callers = list(wf.items()) + [(f"examples/{os.path.basename(p)}", load(p))
                              for p in glob.glob(f"{root}/examples/per-app/*.yml")]
LEVEL = {"none": 0, "read": 1, "write": 2}
def level(block, scope):  # a permissions map, or read-all / write-all
    return LEVEL[block.split("-")[0]] if isinstance(block, str) else LEVEL[block.get(scope, "none")]
bad, calls = [], 0
for cname, doc in callers:
    # OpenSSF Scorecard flags write access granted at the top of a workflow.
    if cname.startswith("examples/") and "write" in str(doc.get("permissions")):
        bad.append(f"{cname} grants write access at the top; grant it in the job")
    for jname, job in (doc.get("jobs") or {}).items():
        m = re.match(r"LeanBytes/workflows-apple/\.github/workflows/([\w.-]+\.yml)@", job.get("uses", ""))
        if not m:
            continue
        calls += 1
        callee = m.group(1)
        if callee not in wf:
            bad.append(f"{cname}:{jname} calls {callee}, which does not exist")
            continue
        # GitHub refuses the whole run, before any job starts, when a called job
        # asks for more than the calling job grants.
        have = job.get("permissions", doc.get("permissions"))
        if have is None:
            bad.append(f"{cname}:{jname} grants no permissions, so the repo's default decides what {callee} gets")
        else:
            for cj, cjob in (wf[callee].get("jobs") or {}).items():
                for scope, v in cjob.get("permissions", wf[callee].get("permissions") or {}).items():
                    if level(have, scope) < LEVEL[v]:
                        bad.append(f"{cname}:{jname} → {callee}: job '{cj}' asks for {scope}: {v}, which the caller doesn't grant")
        wc = (wf[callee].get("on") or {}).get("workflow_call") or {}
        ins, secs = wc.get("inputs") or {}, wc.get("secrets") or {}
        given_in = job.get("with") or {}
        given_sec = job.get("secrets") or {}
        given_sec = {} if given_sec == "inherit" else given_sec
        bad += [f"{cname}:{jname} → {callee}: unknown input '{k}'" for k in given_in if k not in ins]
        bad += [f"{cname}:{jname} → {callee}: required input '{k}' not passed"
                for k, d in ins.items() if (d or {}).get("required") and k not in given_in]
        bad += [f"{cname}:{jname} → {callee}: unknown secret '{k}'" for k in given_sec if k not in secs]
        bad += [f"{cname}:{jname} → {callee}: required secret '{k}' not passed"
                for k, d in secs.items() if (d or {}).get("required") and k not in given_sec]
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print(f"  ok  : all {calls} calls pass exactly what their callee declares")
sys.exit(1 if bad else 0)
PYW
fi

echo
echo "== App Store Connect key: each leg's own, for profiles, notarization and upload =="
# One key served every leg, so a product with legs in two Apple teams could not
# sign one of them (#38). An "alt" leg must get the *_ALT key or none at all.
python3 - "$W" <<'PYASC' || FAIL=1
import json, subprocess, sys
bad, calls = [], 0
KEYS = (("ASC_KEY_ID", "ASC_KEY_ID_ALT"), ("ASC_ISSUER_ID", "ASC_ISSUER_ID_ALT"), ("ASC_KEY_BASE64", "ASC_KEY_ALT_BASE64"))
for f in ("distribute-alpha.yml", "distribute.yml", "distribute-release.yml"):
    p = f"{sys.argv[1]}/{f}"
    doc = json.loads(subprocess.run(["yq", "-o=json", ".", p], capture_output=True, text=True, check=True).stdout)
    declared = doc["on"]["workflow_call"]["secrets"]
    bad += [f"{f}: does not declare {alt}" for _, alt in KEYS if alt not in declared]
    for jname, job in doc["jobs"].items():
        if "/_build-" not in job.get("uses", ""):
            continue
        calls += 1
        for name, alt in KEYS:
            want = f"${{{{ secrets[matrix.leg.asc-key == 'alt' && '{alt}' || '{name}'] }}}}"
            if job["secrets"].get(name) != want:
                bad.append(f"{f}:{jname}: {name} is not the leg's own key")
        if job["with"].get("team") != "${{ matrix.leg.team }}":
            bad.append(f"{f}:{jname}: does not pass the leg's team")
        if "/_build-mac-direct.yml@" in job["uses"] and job["with"].get("profile") != "${{ matrix.leg.profile }}":
            bad.append(f"{f}:{jname}: does not pass the leg's profile choice (#43)")
    text = open(p).read()
    if "altool --upload-app" in text:
        bad.append(f"{f}: uploads must go through testflight-upload.sh, the one definition")
    step = text[text.index("- name: Upload to TestFlight"):]
    step = step[:step.index("testflight-upload.sh")]
    bad += [f"{f}: the upload step gets no {k}" for pair in KEYS for k in pair if f"secrets.{k}" not in step]
    if "rm -f ~/.appstoreconnect/private_keys/AuthKey_*.p8" not in text:
        bad.append(f"{f}: Cleanup leaves the App Store Connect keys on the runner")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print(f"  ok  : all {calls} build calls and all three uploads use each leg's own key; every build gets the leg's team, every Direct build its profile choice")
sys.exit(1 if bad else 0)
PYASC

echo
echo "== profiles: from App Store Connect, before any app code, nowhere in GitHub =="
grep -rln 'PROV_PROF_' "$W" "$ROOT/examples" \
  && { echo "  FAIL: a PROV_PROF_* secret is still declared or passed — profiles come from App Store Connect"; FAIL=1; } \
  || pass "no PROV_PROF_* secret anywhere"
# The one exception is empty: a Direct leg without a profile (#43) signs every target with none.
grep -rh 'PROVISIONING_PROFILE_SPECIFIER=[^$]' "$W" "$ROOT/.github/scripts" | grep -vF '"PROVISIONING_PROFILE_SPECIFIER="' >/dev/null \
  && { echo "  FAIL: a literal PROVISIONING_PROFILE_SPECIFIER signs every target with one profile"; FAIL=1; } \
  || pass "no literal PROVISIONING_PROFILE_SPECIFIER (each target looks up its own, or a leg without a profile sets it empty)"
# Step order: the download must come before Tuist, SwiftPM resolution and the
# pre-build script, so no app code ever runs next to the App Store Connect key.
python3 - "$W" <<'PYO' || FAIL=1
import re, sys
bad = []
for f in ("_build-ios.yml", "_build-mac-store.yml", "_build-mac-direct.yml"):
    names = re.findall(r"^      - name: (.+)$", open(f"{sys.argv[1]}/{f}").read(), re.M)
    if "Download provisioning profiles" not in names:
        bad.append(f"{f}: no 'Download provisioning profiles' step"); continue
    first_app_code = min(i for i, n in enumerate(names)
                         if re.search(r"Tuist|Resolve|Pre-build", n))
    if names.index("Download provisioning profiles") > first_app_code:
        bad.append(f"{f}: profiles are downloaded after app code ran ({names[first_app_code]})")
for b in bad: print(f"  FAIL: {b}")
if not bad: print("  ok  : all three build callees download profiles before any app code runs")
sys.exit(1 if bad else 0)
PYO

echo
echo "== secrets: each reaches only the steps that use it =="
# A secret in a job-level env reaches the app's own pre-build script, SwiftPM
# plugins and the Tuist installer. Per step instead, and only where used.
python3 - "$W" <<'PYS' || FAIL=1
import re, sys
ALLOWED = {
    "ASC_KEY_BASE64": {"Download provisioning profiles", "Notarize"},
    "DEVELOPER_ID_P12_BASE64": {"Set up signing"},
    "APPLE_DISTR_P12_BASE64": {"Verify .p12 envelope (diagnostic)", "Set up keychain"},
    "MAC_DISTR_P12_BASE64": {"Set up keychain"},
    "SUBMODULES_TOKEN": {"Checkout", "Fetch submodules"},
}
bad = []
for f in ("_build-ios.yml", "_build-mac-store.yml", "_build-mac-direct.yml"):
    text = open(f"{sys.argv[1]}/{f}").read()
    jobs = text[text.index("\njobs:"):]
    head, _, steps = jobs.partition("    steps:")
    if "secrets." in head:
        bad.append(f"{f}: a secret in the job-level env")
    for block in re.split(r"\n      - name: ", steps)[1:]:
        name = block.splitlines()[0].strip()
        for secret, allowed in ALLOWED.items():
            if f"secrets.{secret}" in block and name not in allowed:
                bad.append(f"{f}: step '{name}' gets {secret}")
for b in bad: print(f"  FAIL: {b}")
if not bad: print("  ok  : certificates and the App Store Connect key reach only their own steps")
sys.exit(1 if bad else 0)
PYS
# Public repos: anyone signed in to GitHub can download a run's artifacts.
for f in _build-ios _build-mac-store _build-mac-direct; do
  n="$(grep -c '^ *retention-days:' "$W/$f.yml")"
  k="$(grep -c 'retention-days: ${{ github.event.repository.private == false && 1 || inputs.artifact-retention-days }}' "$W/$f.yml")"
  [ "$n" = "$k" ] && [ "$n" != "0" ] && pass "$f.yml keeps artifacts one day in a public repo ($k upload(s))" \
    || { echo "  FAIL: $f.yml — $k of $n uploads cap retention for public repos"; FAIL=1; }
done

echo
echo "== environment: the jobs that sign or publish, never prepare, the tests or a PR =="
# An app can keep its secrets in an environment limited to main and its release
# tags. A job that calls a reusable workflow can't name one, so the jobs here do:
# each build job and each publish job, and nothing a pull request runs.
python3 - "$W" <<'PYE' || FAIL=1
import glob, json, os, subprocess, sys
load = lambda p: json.loads(subprocess.run(["yq", "-o=json", ".", p], capture_output=True, text=True, check=True).stdout)
WANT = "${{ inputs.environment }}"
SIGNERS = {"_build-ios.yml": "build", "_build-mac-store.yml": "build", "_build-mac-direct.yml": "build",
           "distribute.yml": "publish", "distribute-release.yml": "publish-release", "distribute-alpha.yml": "publish-alpha"}
bad = []
for p in sorted(glob.glob(f"{sys.argv[1]}/*.yml")):
    f, doc = os.path.basename(p), load(p)
    ins = ((doc.get("on") or {}).get("workflow_call") or {}).get("inputs") or {}
    if f in SIGNERS and (ins.get("environment") or {}).get("default") != "":
        bad.append(f"{f}: no 'environment' input that defaults to none")
    if f not in SIGNERS and "environment" in ins:
        bad.append(f"{f}: takes an environment, which only the workflows that sign or publish may")
    for j, job in (doc.get("jobs") or {}).items():
        if j == SIGNERS.get(f):
            if job.get("environment") != WANT:
                bad.append(f"{f}:{j} does not run in the caller's environment")
        elif "environment" in job:
            bad.append(f"{f}:{j} names an environment: only the jobs that sign or publish may")
        if "/_build-" in job.get("uses", "") and (job.get("with") or {}).get("environment") != WANT:
            bad.append(f"{f}:{j} does not pass the environment on")
for b in bad: print(f"  FAIL: {b}")
if not bad: print("  ok  : every build and publish job runs in the caller's environment; prepare, the tests and the PR jobs never do")
sys.exit(1 if bad else 0)
PYE

echo
echo "== submodules: SUBMODULES_TOKEN fetches them, and nothing keeps it =="
# github.token cannot read a private submodule of another owner (MacPacker's
# test archives). With SUBMODULES_TOKEN set, every checkout that fetches
# submodules leaves them to fetch-submodules.sh, which gives the token to git
# through its environment only: the app's own code runs later in the same job.
python3 - "$ROOT" <<'PYSUB' || FAIL=1
import glob, json, os, re, subprocess, sys
def load(p):
    return json.loads(subprocess.run(["yq", "-o=json", ".", p], capture_output=True, text=True, check=True).stdout)
wf = {os.path.basename(p): load(p) for p in glob.glob(f"{sys.argv[1]}/.github/workflows/*.yml")}
COND, PASS = "${{ secrets.SUBMODULES_TOKEN == '' }}", "${{ secrets.SUBMODULES_TOKEN }}"
takes = lambda doc: "SUBMODULES_TOKEN" in (((doc.get("on") or {}).get("workflow_call") or {}).get("secrets") or {})
bad, n, calls = [], 0, 0
for f, doc in sorted(wf.items()):
    for j, job in (doc.get("jobs") or {}).items():
        steps = job.get("steps") or []
        if "SUBMODULES_TOKEN" in json.dumps(job.get("env") or {}):
            bad.append(f"{f}:{j}: SUBMODULES_TOKEN in the job-level env")
        for i, s in enumerate(steps):
            if "submodules" in (s.get("with") or {}):
                n += 1
                if s["with"]["submodules"] != COND:
                    bad.append(f"{f}:{j}: the checkout fetches submodules whether or not SUBMODULES_TOKEN is set")
                if not any((t.get("env") or {}).get("SUBMODULES_TOKEN") == PASS and "fetch-submodules.sh" in (t.get("run") or "")
                           for t in steps[i + 1:]):
                    bad.append(f"{f}:{j}: no later step runs fetch-submodules.sh with the token")
                if not takes(doc):
                    bad.append(f"{f}: does not declare SUBMODULES_TOKEN")
            elif "secrets.SUBMODULES_TOKEN" in json.dumps(s) and "fetch-submodules.sh" not in (s.get("run") or ""):
                bad.append(f"{f}:{j}: step '{s.get('name')}' gets SUBMODULES_TOKEN")
        m = re.match(r"LeanBytes/workflows-apple/\.github/workflows/([\w.-]+\.yml)@", job.get("uses", ""))
        if m and takes(wf.get(m.group(1), {})):
            calls += 1
            if (job.get("secrets") or {}).get("SUBMODULES_TOKEN") != PASS or not takes(doc):
                bad.append(f"{f}:{j}: does not take SUBMODULES_TOKEN and pass it on to {m.group(1)}")
for b in bad: print(f"  FAIL: {b}")
if not bad: print(f"  ok  : all {n} submodule checkouts leave them to fetch-submodules.sh when the token is set; all {calls} calls pass it on")
sys.exit(1 if bad or not n else 0)
PYSUB
# The script, against real repos: without the token it leaves the submodule to
# the checkout; with it the submodule is there even though it is marked
# `update = none` (how an app keeps a private one out of fork PRs), the token
# is nowhere in .git, and its base64, which Actions does not mask by itself,
# is masked.
T=$(mktemp -d)
(
  set -e
  export HOME="$T" GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL="$T/gitconfig" \
         GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
  git config --global protocol.file.allow always   # the submodule's URL is a local path
  git init -q -b main "$T/sub"; echo x > "$T/sub/f"; git -C "$T/sub" add f; git -C "$T/sub" commit -qm sub
  git init -q -b main "$T/super"; git -C "$T/super" submodule add -q "$T/sub" lib
  git -C "$T/super" config -f .gitmodules submodule.lib.update none; git -C "$T/super" commit -qam super
  git clone -q "$T/super" "$T/without"; git clone -q "$T/super" "$T/with"
  (cd "$T/without" && SUBMODULES_TOKEN= bash "$ROOT/.github/scripts/fetch-submodules.sh") >"$T/without.log" 2>&1
  (cd "$T/with" && SUBMODULES_TOKEN=tok-s3cret bash "$ROOT/.github/scripts/fetch-submodules.sh") >"$T/with.log" 2>&1
) || { echo "  FAIL: fetch-submodules.sh failed"; cat "$T"/*.log 2>/dev/null; FAIL=1; }
B64=$(printf 'x-access-token:%s' tok-s3cret | base64 | tr -d '\n')
[ -z "$(ls -A "$T/without/lib" 2>/dev/null)" ] && pass "no token: the submodules are the checkout's" \
  || { echo "  FAIL: fetched the submodules without a token"; FAIL=1; }
[ -f "$T/with/lib/f" ] && pass "token: fetches the submodules, \`update = none\` ones too" \
  || { echo "  FAIL: the token did not fetch the submodule"; FAIL=1; }
grep -rqF -e tok-s3cret -e "$B64" "$T/with/.git" \
  && { echo "  FAIL: the token was written into .git"; FAIL=1; } || pass "token: written nowhere in .git"
grep -qxF "::add-mask::$B64" "$T/with.log" && pass "token: its base64 is masked in the log" \
  || { echo "  FAIL: the token's base64 is not masked"; FAIL=1; }
rm -rf "$T"

echo
echo "== signing: every ephemeral keychain disarms its auto-lock =="
# A keychain straight out of `security create-keychain` inherits lock-on-sleep +
# a 300s idle-lock, which fires mid-archive and hangs codesign on an unlock
# prompt no headless runner answers. Every signing path must follow the create
# with `set-keychain-settings` (no -t/-l ⇒ no timeout) and an explicit unlock.
kc() { # name file
  local body; body="$(grep -A 15 'security create-keychain' "$ROOT/$2")"
  grep -q 'security set-keychain-settings' <<<"$body" \
    && grep -q 'security unlock-keychain' <<<"$body" \
    && pass "$1" || { echo "  FAIL: $1 — create-keychain is not followed by set-keychain-settings + unlock-keychain"; FAIL=1; }
  if grep -qE 'set-keychain-settings.*(-[a-z]*[tl])' <<<"$body"; then
    echo "  FAIL: $1 — set-keychain-settings must carry no -t/-l, or the fuse is only lengthened"; FAIL=1
  else
    pass "$1 — no -t/-l, so no timeout at all"
  fi
}
kc "build-direct.sh"       .github/scripts/build-direct.sh
kc "_build-mac-store.yml"  .github/workflows/_build-mac-store.yml
kc "_build-ios.yml"        .github/workflows/_build-ios.yml

echo
echo "== publish gate: a cancelled build must not publish =="
# `!= 'failure'` alone lets a wedged/evicted build job through, shipping half a
# release. 'skipped' stays permitted (a product without a leg of some kind). A
# release has the same three build jobs: its legs ship together.
for pair in distribute:3 distribute-alpha:3 distribute-release:3; do
  wf="${pair%%:*}"; want="${pair##*:}"
  g="$(grep -c "result != 'cancelled'" "$W/$wf.yml")"
  [ "$g" -eq "$want" ] && pass "$wf.yml excludes cancelled for all $want build job(s)" \
    || { echo "  FAIL: $wf.yml — expected $want \"result != 'cancelled'\" guards, found $g"; FAIL=1; }
done

echo
echo "== runs-on: every input-driven job takes a vars override =="
# The per-app shell's runs-on-* input is the default; a same-named repo Variable
# overrides it with no commit. Unset is '' (falsy), so the input must remain the
# right-hand side of the ||, and the variable must NOT be wrapped in fromJSON —
# it carries a bare label, not JSON.
ro() { # var  file  input-expression
  local got; got="$(grep -F "runs-on: \${{ vars.$1" "$ROOT/$2" || true)"
  [ -n "$got" ] || { echo "  FAIL: $2 — no vars.$1 override on runs-on"; FAIL=1; return; }
  grep -qF "vars.$1 || fromJSON(inputs.$3)" <<<"$got" \
    && pass "$2 ← vars.$1" \
    || { echo "  FAIL: $2 — override must read: vars.$1 || fromJSON(inputs.$3)"; echo "    got:$got"; FAIL=1; }
  grep -qF "fromJSON(vars.$1" <<<"$got" && { echo "  FAIL: $2 — vars.$1 must not be fromJSON'd; it is a bare label"; FAIL=1; } || true
}
# The invariant, not just the known sites: no workflow may hardcode a runner. A
# literal runs-on is a job the caller cannot point anywhere, and if anything
# needs: it the whole pipeline deadlocks — silently, because a job queued for a
# runner that does not exist never goes red. selftest.yml is the one exception
# (this repo has no self-hosted runner at all; see #14).
lit="$(grep -l "^    runs-on: [^$]" "$W"/*.yml 2>/dev/null \
       | xargs -I{} basename {} | grep -vx 'selftest.yml' || true)"
[ -z "$lit" ] && pass "no workflow hardcodes a runner (except selftest.yml)" \
  || { echo "  FAIL: literal runs-on in: $lit — every job must take an input"; FAIL=1; }

ro RUNS_ON_BUILD_MAC_DIRECT .github/workflows/_build-mac-direct.yml runs-on
ro RUNS_ON_BUILD_MAC_STORE  .github/workflows/_build-mac-store.yml  runs-on
ro RUNS_ON_BUILD_IOS        .github/workflows/_build-ios.yml        runs-on
ro RUNS_ON_TEST             .github/workflows/_test.yml             runs-on
ro RUNS_ON_BUILD            .github/workflows/distribute-pr.yml     runs-on-build
ro RUNS_ON_DISCOVER         .github/workflows/distribute-pr.yml     runs-on-discover
for wf in distribute distribute-release distribute-alpha; do
  ro RUNS_ON_PUBLISH ".github/workflows/$wf.yml" runs-on-publish
  ro RUNS_ON_PREPARE ".github/workflows/$wf.yml" runs-on-prepare
done

echo
echo "== changelog: every type the apps render reaches the notes =="
# The apps' What's New views know feat/fix/core/lang/release. CI knew three, so
# six MacPacker releases shipped without their lang items (#17). chore stays a
# silent drop; anything else must be dropped LOUDLY, never silently, and never
# onto stdout — stdout IS the release notes.
CL="$ROOT/.github/scripts/changelog-from-json.sh"
cat > /tmp/cl-types.json <<'JSON'
{"versions":[{"version":"1.0.0","items":[
  {"type":"feat","title":{"en":"F"}},   {"type":"fix","title":{"en":"B"}},
  {"type":"core","title":{"en":"C"}},   {"type":"lang","title":{"en":"L"}},
  {"type":"release","title":{"en":"A"}},{"type":"chore","title":{"en":"Internal"}},
  {"type":"l10n","title":{"en":"Typo"}}
]}]}
JSON
SUM=/tmp/cl-summary.md; : > "$SUM"
OUT="$(CHANGELOG_PATH=/tmp/cl-types.json VERSION=1.0.0 GITHUB_STEP_SUMMARY="$SUM" bash "$CL" 2>/tmp/cl.err)"
for sec in "New Features" "Bug Fixes" "Improvements" "Localization" "Announcements"; do
  grep -qxF "### $sec" <<<"$OUT" && pass "renders ### $sec" \
    || { echo "  FAIL: '### $sec' missing from the notes"; FAIL=1; }
done
grep -q "Internal" <<<"$OUT" && { echo "  FAIL: chore leaked into customer-facing notes"; FAIL=1; } \
  || pass "chore dropped from the notes"
grep -q "chore" /tmp/cl.err && { echo "  FAIL: chore warned about; it is a deliberate silent drop"; FAIL=1; } \
  || pass "chore dropped silently (no warning)"
grep -q "Typo" <<<"$OUT" && { echo "  FAIL: unknown type 'l10n' rendered; it must be dropped"; FAIL=1; } \
  || pass "unknown type dropped from the notes"
grep -q "::warning::.*l10n" /tmp/cl.err && pass "unknown type warned on stderr" \
  || { echo "  FAIL: unknown type 'l10n' dropped silently — the #17 bug"; FAIL=1; }
grep -q "l10n" "$SUM" && pass "unknown type reaches \$GITHUB_STEP_SUMMARY" \
  || { echo "  FAIL: unknown type missing from the step summary"; FAIL=1; }
grep -q "::warning::" <<<"$OUT" && { echo "  FAIL: a warning reached stdout — stdout is the release notes"; FAIL=1; } \
  || pass "warnings never touch stdout"

# The GitHub (pre-)release names each item's GitHub issues, which GitHub links;
# the appcast (stdout) doesn't, since Sparkle would show them as plain text.
cat > /tmp/cl-refs.json <<'JSON'
{"versions":[{"version":"1.0.0","items":[
  {"type":"feat","title":{"en":"Open"},"issues":["489"]},
  {"type":"fix","title":{"en":"Two"},"issues":["#468","471"]},
  {"type":"fix","title":{"en":"Jira"},"issues":["LB-569"]},
  {"type":"fix","title":{"en":"Bare"},"issues":"52"},
  {"type":"fix","title":{"en":"None"},"issues":[]}
]}]}
JSON
REFS=/tmp/cl-refs.md
OUT="$(CHANGELOG_PATH=/tmp/cl-refs.json VERSION=1.0.0 ISSUE_REFS_OUT="$REFS" bash "$CL" 2>/dev/null)"
[ "$(cat "$REFS")" = $'### New Features\n* Open (#489)\n\n### Bug Fixes\n* Two (#468, #471)\n* Jira\n* Bare (#52)\n* None' ] \
  && pass "ISSUE_REFS_OUT: each GitHub issue after its line, \"489\" and \"#489\" alike; Jira keys stay out" \
  || { echo "  FAIL: notes with issues: $(cat "$REFS")"; FAIL=1; }
grep -q "(#" <<<"$OUT" && { echo "  FAIL: issue numbers reached stdout, the appcast's notes"; FAIL=1; } \
  || pass "stdout, the appcast's notes, stays without them"
echo stale > "$REFS"
CHANGELOG_PATH=/tmp/cl-refs.json VERSION=9.9.9 ISSUE_REFS_OUT="$REFS" bash "$CL" >/dev/null 2>&1
[ ! -s "$REFS" ] && pass "no notes for the version: the file is emptied, never left from an earlier run" \
  || { echo "  FAIL: ISSUE_REFS_OUT kept '$(cat "$REFS")'"; FAIL=1; }
# Each orchestrator writes the file github-release.sh reads.
for pair in 'distribute.yml:/tmp/release-notes-$id.md' 'distribute-release.yml:/tmp/release-notes.md'; do
  f=${pair%%:*} p=${pair#*:}
  grep -qF "ISSUE_REFS_OUT=\"$p\"" "$W/$f" || grep -qF "ISSUE_REFS_OUT=$p " "$W/$f" || { echo "  FAIL: $f doesn't write $p"; FAIL=1; continue; }
  grep -qF "$p" "$ROOT/.github/scripts/github-release.sh" && pass "$f writes $p, which github-release.sh reads" \
    || { echo "  FAIL: github-release.sh doesn't read $p"; FAIL=1; }
done
rm -f /tmp/cl-refs.json "$REFS"

echo
echo "== timeouts: the build ceilings are callable, not literals =="
# Parameterising the job ceiling alone would be a trap: the Archive step's own
# cap would silently bite first for anyone who raised the job (#18).
for f in _build-mac-direct _build-mac-store _build-ios; do
  b="$W/$f.yml"
  grep -qF 'timeout-minutes: ${{ inputs.job-timeout-minutes }}' "$b" \
    && grep -qF 'timeout-minutes: ${{ inputs.archive-timeout-minutes }}' "$b" \
    && pass "$f.yml: job + archive ceilings both take inputs" \
    || { echo "  FAIL: $f.yml still hardcodes a build or archive timeout"; FAIL=1; }
done
BUILD_CALLS='_build-mac-direct.yml@\|_build-mac-store.yml@\|_build-ios.yml@'
for wf in distribute distribute-release distribute-alpha; do
  b="$W/$wf.yml"
  n="$(grep -c 'job-timeout-minutes: ${{ inputs.build-timeout-minutes }}' "$b" || true)"
  c="$(grep -c "$BUILD_CALLS" "$b" || true)"
  [ "$n" = "$c" ] && [ "$n" != "0" ] && pass "$wf.yml forwards the ceilings to all $c build call(s)" \
    || { echo "  FAIL: $wf.yml forwards to $n of $c build call(s) — an input nothing forwards is unreachable"; FAIL=1; }
done

echo
echo "== distribute-pr: every leg compiles, unconditionally =="
# The PR job must compile what the merge will build: one matrix entry per leg,
# each with that leg's scheme, configuration AND destination. It must also
# compile whether or not tests run — gating the build on run-tests made this an
# 11-second no-op for every app using the `swift` test runner, whose tests never
# open the Xcode project (#21).
PRWF="$W/distribute-pr.yml"
jobblk() { awk -v j="  $1:" '$0==j{f=1;next} f&&/^  [a-z][a-z0-9_-]*:[ ]*$/{f=0} f' "$PRWF"; }
stepblk() { awk -v n="$1" 'index($0,"- name: "n){f=1;next} f&&/^      - name: /{f=0} f'; }
b="$(jobblk compile)"
[ -n "$b" ] || { echo "  FAIL: distribute-pr.yml has no 'compile' job — nothing compiles"; FAIL=1; }
grep -q "needs.discover.outputs.legs" <<<"$b" && grep -q "needs.discover.outputs.has-any == 'true'" <<<"$b" \
  && pass "compile fans out over every leg (gated on has-any)" \
  || { echo "  FAIL: compile must matrix over legs and gate on has-any"; FAIL=1; }
for k in scheme configuration destination; do
  grep -q "matrix.leg.$k" <<<"$b" && pass "compile takes each leg's $k" \
    || { echo "  FAIL: compile must use matrix.leg.$k — another pairing never ships"; FAIL=1; }
done
grep -qE "^ *if:.*run-tests" <<<"$b" \
  && { echo "  FAIL: compile gates a step on run-tests — compiling must not depend on testing (#21)"; FAIL=1; } \
  || pass "compile has no run-tests gate"
c="$(stepblk 'Compile (no signing)' <<<"$b")"
[ -n "$c" ] || { echo "  FAIL: compile has no 'Compile (no signing)' step"; FAIL=1; }
grep -q "^ *if:" <<<"$c" \
  && { echo "  FAIL: the Compile step is conditional — a build that can skip itself is how #21 hid"; FAIL=1; } \
  || pass "the Compile step is unconditional"
grep -q "CODE_SIGNING_ALLOWED=NO" <<<"$c" && ! grep -q "xcodebuild archive" <<<"$c" \
  && pass "compiles unsigned, without archiving" \
  || { echo "  FAIL: compile must build unsigned (fork PRs get no secrets) and must not archive"; FAIL=1; }
for o in legs has-any; do
  grep -q "      $o: \${{ steps.d.outputs.$o }}" "$PRWF" \
    && pass "discover forwards $o" \
    || { echo "  FAIL: discover does not forward $o — the compile has nothing to fan out from"; FAIL=1; }
done

echo
echo "== post-build hook: declared, invoked safely, forwarded everywhere =="
# An app must be able to inspect what it just built. The hook takes the .app on
# every path — never the .pkg or .ipa — so a caller's script needs no
# per-channel branch, and an input nothing forwards is unreachable (#18).
for f in distribute-pr distribute distribute-release distribute-alpha _build-mac-direct _build-mac-store _build-ios; do
  grep -q "^      post-build-script:" "$W/$f.yml" && pass "$f.yml declares post-build-script" \
    || { echo "  FAIL: $f.yml has no post-build-script input"; FAIL=1; }
done
# Each orchestrator must hand it to every build callee it calls.
for wf in distribute distribute-release distribute-alpha; do
  n="$(grep -c 'post-build-script: ${{ inputs.post-build-script }}' "$W/$wf.yml" || true)"
  c="$(grep -c "$BUILD_CALLS" "$W/$wf.yml" || true)"
  [ "$n" = "$c" ] && [ "$n" != "0" ] && pass "$wf.yml forwards it to all $c build call(s)" \
    || { echo "  FAIL: $wf.yml forwards to $n of $c build call(s) — unreachable from an app repo"; FAIL=1; }
done
# The space trap: a store configuration like "Release Store" puts a space in
# BUILT_PRODUCTS_DIR, so an unquoted path passes on one leg and fails on the
# other. Every invocation must quote its argument.
bad="$(grep -rn 'bash "\$POST_BUILD_SCRIPT" [^"]' "$W" || true)"
[ -z "$bad" ] && pass "every invocation quotes the bundle path" \
  || { echo "  FAIL: unquoted post-build argument — breaks on a configuration with a space:"; echo "$bad"; FAIL=1; }
# The callees hand over the .app from the ARCHIVE, not the exported artifact:
# the store callees export a .pkg / .ipa, and the hook contract is a bundle.
for f in _build-mac-store _build-ios; do
  grep -q 'app.xcarchive/Products/Applications' "$W/$f.yml" \
    && pass "$f.yml passes the archived .app" \
    || { echo "  FAIL: $f.yml must pass the .app inside the archive"; FAIL=1; }
done
grep -q 'ARCHIVE/Products/Applications' "$ROOT/.github/scripts/build-direct.sh" \
  && pass "build-direct.sh passes the archived .app" \
  || { echo "  FAIL: build-direct.sh post-build must use the archived .app"; FAIL=1; }
# One phase <-> one step: the script owns the logic, the workflow calls it.
for ph in profiles setup signing archive post-build export notarize staple verify package verify-packages cleanup; do
  grep -q "build-direct.sh $ph\$" "$W/_build-mac-direct.yml" \
    && grep -qE "^  $ph\) +phase_" "$ROOT/.github/scripts/build-direct.sh" \
    || { echo "  FAIL: phase '$ph' is not both a build-direct.sh phase and an _build-mac-direct.yml step"; FAIL=1; }
done
pass "build-direct.sh phases and _build-mac-direct.yml steps stay in lockstep"

echo
echo "== post-build: resolving the product survives a huge settings dump =="
# `awk … exit` behind a PIPE leaves printf writing into a closed reader. Once
# the dump passes the 64 KiB pipe buffer, printf takes SIGPIPE and pipefail
# fails the step — so the hook died on any scheme with more than one target,
# while a single-target scheme passed on output size alone (#28). A here-string
# is a temp file: no reader to disappear.
BIG=/tmp/sbs-big.txt
python3 - "$BIG" <<'PYGEN'
import sys
L = ["    ACTION = build",
     "    BUILT_PRODUCTS_DIR = /Users/x/DerivedData/Build/Products/Release Store",
     "    FULL_PRODUCT_NAME = My App.app"]
L += ["    SETTING_%05d = padding-%s" % (i, "x" * 40) for i in range(3000)]
open(sys.argv[1], "w").write("\n".join(L) + "\n")
PYGEN
sz=$(wc -c < "$BIG" | tr -d ' ')
[ "$sz" -gt 65536 ] && pass "fixture is ${sz}B — past the 64 KiB pipe buffer" \
  || { echo "  FAIL: fixture only ${sz}B, would not reach the buffer limit"; FAIL=1; }

# The extraction exactly as the compile job runs it. Repeated: the pipe form's
# failure is a race (9/10 on a real dump), so pin the fix, not the bug.
extract() {
  set -euo pipefail
  local settings; settings=$(cat "$BIG")
  local d n
  d=$(awk -F' = ' '/^ *BUILT_PRODUCTS_DIR = /{print $2; exit}' <<<"$settings")
  n=$(awk -F' = ' '/^ *FULL_PRODUCT_NAME = /{print $2; exit}' <<<"$settings")
  printf '%s/%s' "$d" "$n"
}
bad=0
for _ in 1 2 3 4 5; do
  GOT=$(extract 2>/dev/null) || { bad=$((bad+1)); continue; }
  [ "$GOT" = "/Users/x/DerivedData/Build/Products/Release Store/My App.app" ] || bad=$((bad+1))
done
[ "$bad" -eq 0 ] && pass "5/5 clean extractions, space in the path preserved" \
  || { echo "  FAIL: $bad/5 extractions failed or returned the wrong path"; FAIL=1; }

grep -q "printf '%s" "$PRWF" \
  && { echo "  FAIL: a printf|awk pipe is back in distribute-pr.yml — SIGPIPE on any multi-target scheme (#28)"; FAIL=1; } \
  || pass "no printf|awk pipe remains"
n=$(grep -c "awk -F' = ' '/^ \*BUILT_PRODUCTS_DIR = /{print \$2; exit}' <<<" "$PRWF" || true)
[ "$n" = "1" ] && pass "the compile job uses the here-string form" \
  || { echo "  FAIL: expected 1 here-string extraction, found $n"; FAIL=1; }
n=$(grep -c "xcodebuild -showBuildSettings failed for scheme" "$PRWF" || true)
[ "$n" = "1" ] && pass "a showBuildSettings failure is surfaced instead of dying silently" \
  || { echo "  FAIL: showBuildSettings stderr is discarded"; FAIL=1; }
rm -f "$BIG"

echo
echo "== actions: nothing left on the deprecated Node 20 runtime =="
# GitHub is forcing Node 20 actions onto Node 24 and will stop doing so. The
# cache SUB-actions lagged at v4 (node20) while actions/cache itself was already
# v5 (node24) in the same files — mixed majors, and only the sub-actions warned.
# A minimum per action, not an exact pin, so this does not go stale on every
# upstream release; an UNKNOWN action fails too, forcing a deliberate choice.
python3 - "$ROOT" <<'PYCHK' || FAIL=1
import glob, os, re, sys
MIN = {            # first major running on node24
    "actions/checkout": 6,
    "actions/cache": 5,
    "actions/cache/restore": 5,
    "actions/cache/save": 5,
    "actions/upload-artifact": 7,
    "actions/download-artifact": 8,
    "actions/attest": 3,
}
bad = []
seen = set()
for f in sorted(glob.glob(os.path.join(sys.argv[1], ".github/workflows/*.yml"))):
    for n, line in enumerate(open(f), 1):
        m = re.search(r"uses:\s*(actions/[\w./-]+)@v(\d+)", line)
        if not m:
            continue
        name, major = m.group(1), int(m.group(2))
        seen.add(name)
        where = f"{os.path.basename(f)}:{n}"
        if name not in MIN:
            bad.append(f"{where}  {name}@v{major} is not in the known-good table — "
                       f"check its runtime and add a minimum")
        elif major < MIN[name]:
            bad.append(f"{where}  {name}@v{major} runs on node20; needs >= v{MIN[name]}")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print(f"  ok  : all {len(seen)} distinct actions are on a node24 major")
sys.exit(1 if bad else 0)
PYCHK

echo
echo "== shared scripts: checked out at the called workflow's own commit =="
# `github.job_workflow_sha` does not exist: it came out empty, actions/checkout
# took the default branch, and every pinned caller ran main's scripts (#34).
python3 - "$ROOT/.github/workflows" <<'PYREF' || FAIL=1
import glob, os, re, sys
WANT = "${{ job.workflow_sha || 'job.workflow_sha-is-empty' }}"
bad, n = [], 0
for f in sorted(glob.glob(os.path.join(sys.argv[1], "*.yml"))):
    for step in re.split(r"\n(?=\s*- )", open(f).read()):
        if "repository: LeanBytes/workflows-apple" not in step:
            continue
        n += 1
        m = re.search(r"^\s*ref:\s*(.+?)\s*$", step, re.M)
        if not m or m.group(1) != WANT:
            bad.append(f"{os.path.basename(f)}: shared scripts checked out at "
                       f"{m.group(1) if m else 'no ref, i.e. the default branch'}")
if not n:
    bad.append("no shared-script checkout found")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print(f"  ok  : all {n} shared-script checkouts use the called workflow's own commit and fail when it is empty")
sys.exit(1 if bad else 0)
PYREF

echo
echo "== every call names this repo, at one tag =="
# v0.6.5 moved the repo from workflows-macos; a call left on the old name still runs, from the old repo.
OLD=$(grep -rnE '(uses|repository):[[:space:]]*LeanBytes/workflows-macos' "$ROOT/.github/workflows" "$ROOT/examples")
TAGS=$(grep -rhoE 'LeanBytes/workflows-apple/\.github/workflows/[A-Za-z0-9_.-]+@[A-Za-z0-9_.-]+' "$ROOT/.github/workflows" "$ROOT/examples" | sed 's/.*@//' | sort -u)
if [ -n "$OLD" ]; then
  echo "  FAIL: still calls the old repo:"; echo "$OLD" | sed 's/^/    /'; FAIL=1
elif [ "$(printf '%s\n' "$TAGS" | grep -c .)" -ne 1 ]; then
  echo "  FAIL: calls into this repo pin '$(echo $TAGS)', not one tag"; FAIL=1
else
  pass "every call and shared-script checkout names LeanBytes/workflows-apple, all at $TAGS"
fi

echo
echo "== MIGRATING.md: every retired product-file key names its replacement =="
python3 - "$PY" "$ROOT/MIGRATING.md" <<'PYMIG' || FAIL=1
import re, sys
block = re.search(r"^RETIRED = \{(.*?)^\}", open(sys.argv[1]).read(), re.M | re.S).group(1)
keys = re.findall(r'^\s*"([a-z0-9-]+)":', block, re.M)
doc = open(sys.argv[2]).read()
missing = [k for k in keys if f"`{k}`" not in doc]
for k in missing:
    print(f"  FAIL: retired key '{k}' is missing from MIGRATING.md")
if keys and not missing:
    print(f"  ok  : all {len(keys)} retired keys are in MIGRATING.md")
sys.exit(1 if missing or not keys else 0)
PYMIG

echo
echo "== Tuist: the app's own pin, never latest =="
# Tuist 4 has no --version, so the probe always failed and every build ran
# `mise use tuist@latest`: it rewrote the app's pin to latest, and on 2026-10-22
# latest stopped resolving (#39).
python3 - "$ROOT" <<'PYTUIST' || FAIL=1
import glob, os, re, sys
files = sorted(glob.glob(os.path.join(sys.argv[1], ".github/workflows/*.yml"))
               + glob.glob(os.path.join(sys.argv[1], ".github/scripts/*.sh")))
bad, n = [], 0
for f in files:
    code = [l for l in open(f).read().splitlines() if not l.lstrip().startswith("#")]
    for i, l in enumerate(code):
        for banned in ("mise use", "tuist --version", "tuist@latest"):
            if banned in l:
                bad.append(f"{os.path.basename(f)}: runs {banned!r}")
        if re.search(r"\bmise install\b", l):
            n += 1
            after = " ".join(code[i + 1:i + 3])
            if "mise which tuist" not in after or "mise exec -- tuist version" not in after:
                bad.append(f"{os.path.basename(f)}: a Tuist install without the pin check and 'tuist version'")
if not n:
    bad.append("no Tuist install found")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print(f"  ok  : all {n} Tuist installs use the app's pin, stop without one and log 'tuist version'")
sys.exit(1 if bad else 0)
PYTUIST

echo
echo "== appcast-downloads-from-github: off changes nothing, on puts the ZIP on GitHub first =="
# Each list is the publish job from the S3 upload on. The publish job is the
# last in both files. Off is v0.6.6's step list, so it is spelled out rather
# than derived.
python3 - "$W" <<'PYORDER' || FAIL=1
import re, sys
ON = "if: inputs.appcast-downloads-from-github\n"
OFF = "!inputs.appcast-downloads-from-github }}\n"
WANT = {
    "distribute.yml": ("publish",
        ["Upload DMG + ZIP to S3 (per direct leg)", "Attest DMG + ZIP", "Download Sparkle", "Update Sparkle beta appcast (per direct leg)",
         "Push beta tag + create pre-release (per direct product)", "Write summary", "Cleanup"],
        ["Upload DMG + ZIP to S3 (per direct leg)", "Attest DMG + ZIP", "Push beta tag + create pre-release, before the appcast (per direct product)",
         "Download Sparkle", "Update Sparkle beta appcast (per direct leg)", "Write summary", "Cleanup"]),
    "distribute-release.yml": ("publish-release",
        ["Upload DMG + ZIP to S3", "Upload Changelog.json to S3", "Attest DMG + ZIP", "Download Sparkle", "Update Sparkle stable appcast",
         "Create GitHub Release", "Attach DMG + ZIP to GH Release", "Write release summary", "Cleanup"],
        ["Upload DMG + ZIP to S3", "Upload Changelog.json to S3", "Attest DMG + ZIP", "Create GitHub Release + attach DMG + ZIP, before the appcast",
         "Download Sparkle", "Update Sparkle stable appcast", "Write release summary", "Cleanup"]),
}
bad = []
for f, (job, off_order, on_order) in WANT.items():
    text = open(f"{sys.argv[1]}/{f}").read()
    if not re.search(r"^      appcast-downloads-from-github:\n(        .*\n)*?        type: boolean\n        default: false\n", text, re.M):
        bad.append(f"{f}: the input is not a boolean defaulting to false")
    steps = {}
    order = []
    for block in re.split(r"\n      - name: ", text[text.index(f"\n  {job}:\n"):])[1:]:
        name = block.splitlines()[0]
        order.append(name)
        steps[name] = block
    for label, skip, want in (("off", ON, off_order), ("on", OFF, on_order)):
        got = [n for n in order if skip not in steps[n]]
        got = got[got.index(want[0]):]
        if got != want:
            bad.append(f"{f}: order with the input {label}: {got}")
    late = [n for n in order if OFF in steps[n]]
    early = on_order[on_order.index("Download Sparkle") - 1]
    if len(late) != len(off_order) - len(on_order) + 1 or ON not in steps[early]:
        bad.append(f"{f}: {late} and '{early}' need opposite if:s")
    for n in late:
        cmd = re.search(r"^        run: (.+)$", steps[n], re.M).group(1)
        if cmd not in steps[early]:
            bad.append(f"{f}: '{early}' doesn't run what '{n}' runs: {cmd}")
    # On, the assets go up whatever attach-release-assets says.
    forced = ("inputs.attach-release-assets || inputs.appcast-downloads-from-github" in text if job == "publish"
              else "attach-release-assets" not in steps[early]
                   and "if: ${{ inputs.attach-release-assets && !inputs.appcast-downloads-from-github }}" in steps["Attach DMG + ZIP to GH Release"])
    if not forced:
        bad.append(f"{f}: the input must attach the assets whatever attach-release-assets says")
    appcast = steps[[n for n in order if "appcast" in n and n.startswith("Update Sparkle")][0]]
    gen = appcast.index("/tmp/sparkle/bin/generate_appcast")
    if not -1 < appcast.find("github-release.sh download-prefix") < gen:
        bad.append(f"{f}: nothing checks the ZIP before generate_appcast")
    if '${PREFIX:+--download-url-prefix "$PREFIX"}' not in appcast[gen:]:
        bad.append(f"{f}: generate_appcast doesn't take the checked prefix")
    if '[ "$DOWNLOADS_FROM_GITHUB" = "true" ]; then' not in appcast:
        bad.append(f"{f}: the prefix isn't conditional on the input")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print("  ok  : off keeps today's order, on publishes to GitHub and checks the ZIP before generate_appcast, in both orchestrators")
sys.exit(1 if bad else 0)
PYORDER

echo
echo "== attestations: the publish job signs the DMG + ZIP, and no other job can =="
python3 - "$W" <<'PYATT' || FAIL=1
import json, re, subprocess, sys
bad = []
for f, job in (("distribute.yml", "publish"), ("distribute-release.yml", "publish-release")):
    doc = json.loads(subprocess.run(["yq", "-o=json", ".", f"{sys.argv[1]}/{f}"], capture_output=True, text=True, check=True).stdout)
    # The build jobs run the app's own code: a pre-build script or a SwiftPM
    # plugin must not be able to mint a signing token.
    bad += [f"{f}: '{j}' can mint an OIDC token" for j, d in doc["jobs"].items()
            if j != job and "id-token" in d.get("permissions", doc.get("permissions") or {})]
    perms = doc["jobs"][job].get("permissions") or {}
    if perms.get("id-token") != "write" or perms.get("attestations") != "write":
        bad.append(f"{f}: '{job}' needs id-token: write and attestations: write")
    steps = doc["jobs"][job]["steps"]
    att = [i for i, s in enumerate(steps) if s.get("uses", "").startswith("actions/attest@")]
    if len(att) != 1:
        bad.append(f"{f}: '{job}' has {len(att)} attest steps, not one")
        continue
    cond = steps[att[0]].get("if", "")
    # A private repo needs Enterprise Cloud for attestations; without it the step fails the publish.
    if steps[att[0]].get("id") != "attest" or "github.event.repository.private == false" not in cond \
            or "needs.build-mac-direct.result == 'success'" not in cond:
        bad.append(f"{f}: the attest step needs id 'attest' and must run only for a Direct build in a public repo: {cond}")
    for i, s in enumerate(steps):
        if re.search(r"github-release\.sh (attach|beta)(\s|$)", s.get("run", "")) and (
                i < att[0] or (s.get("env") or {}).get("ATTESTATION_BUNDLE") != "${{ steps.attest.outputs.bundle-path }}"):
            bad.append(f"{f}: '{s['name']}' uploads the assets without the attestation")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print("  ok  : only the publish jobs can sign, public repos only, and every upload of the DMG + ZIP takes the attestation")
sys.exit(1 if bad else 0)
PYATT

GR="$ROOT/.github/scripts/github-release.sh"
T=$(mktemp -d); mkdir -p "$T/bin" "$T/work"
for d in app pro; do
  a="$T/work/artifacts/mac-direct/mac-direct-build-$d-macos-direct"; mkdir -p "$a"
  : > "$a/$d.dmg"; printf hello > "$a/$d.zip"
done
printf 'pro\037Pro\0372.0.0\037pro-v2.0.0-beta.1\nstore\037Store\0371.0.0\037\n' > "$T/products.tsv"
cat > "$T/bin/gh" <<'SH'
#!/bin/sh
echo "gh $*" >> "$STUB_LOG"
[ "$1 $2" != "release view" ] || [ -n "${RELEASE_EXISTS:-}" ]
SH
cat > "$T/bin/git" <<'SH'
#!/bin/sh
echo "git $*" >> "$STUB_LOG"
case "$1" in rev-parse|ls-remote) [ -n "${TAG_EXISTS:-}" ] ;; esac
SH
cat > "$T/bin/curl" <<'SH'
#!/bin/sh
echo "curl $*" >> "$STUB_LOG"
cat "$CURL_HEADERS"
exit "${CURL_RC:-0}"
SH
chmod +x "$T/bin/"*
# What GitHub really answers: a redirect that says content-length: 0, then the file.
printf 'HTTP/2 302 \r\nlocation: https://assets\r\ncontent-length: 0\r\n\r\nHTTP/2 200 \r\nContent-Length: 5\r\n\r\n' > "$T/ok"
printf 'HTTP/2 302 \r\ncontent-length: 0\r\n\r\nHTTP/2 200 \r\ncontent-length: 6\r\n\r\n' > "$T/size"
printf 'HTTP/2 302 \r\ncontent-length: 5\r\n\r\nHTTP/2 200 \r\n\r\n' > "$T/nosize"
printf 'HTTP/2 404 \r\ncontent-length: 5\r\n\r\n' > "$T/404"
gr() { : > "$T/log"; CAP PATH="$T/bin:$PATH" STUB_LOG="$T/log" GITHUB_REPOSITORY=acme/app PRODUCTS_TSV="$T/products.tsv" CURL_HEADERS="$T/ok" "$@"; }
ops() { grep -oE '^(git (tag|push)|gh release (view|create|upload))' "$T/log" | tr '\n' ';'; }
is() { [ "$RC" -eq 0 ] && [ "$(ops)" = "$2" ] && pass "$1" || bad "$1 — ran '$(ops)', want '$2'"; }
cd "$T/work" || exit 1

gr "$GR" stable v1.0.0
is "stable, off: creates" "gh release create;"
gr RELEASE_EXISTS=1 "$GR" stable v1.0.0
is "stable, off: an existing release isn't looked for, so create still fails as it did" "gh release create;"
gr DOWNLOADS_FROM_GITHUB=true "$GR" stable v1.0.0
is "stable, on, first run: creates" "gh release view;gh release create;"
gr DOWNLOADS_FROM_GITHUB=true RELEASE_EXISTS=1 "$GR" stable v1.0.0
is "stable, on, re-run: keeps the release" "gh release view;"
gr "$GR" attach v1.0.0 nothing-built
is "attach: no assets, nothing to upload" ""
gr "$GR" attach v1.0.0 app
is "attach: uploads, also on a re-run" "gh release upload;"
A=./artifacts/mac-direct/mac-direct-build-app-macos-direct
grep -qxF "gh release upload v1.0.0 --repo acme/app --clobber $A/app.dmg $A/app.zip $A/SHA256SUMS.txt" "$T/log" \
  && pass "the upload clobbers, and takes the DMG, the ZIP and their checksums; no attestation without one" || bad "stable upload arguments: $(cat "$T/log")"
{ [ "$(wc -l <"$A/SHA256SUMS.txt")" -eq 2 ] && ! grep -q / "$A/SHA256SUMS.txt" && (cd "$A" && shasum -a 256 -c SHA256SUMS.txt >/dev/null); } \
  && pass "SHA256SUMS.txt names the DMG and the ZIP bare, so shasum -c passes in a download folder" || bad "SHA256SUMS.txt: $(cat "$A/SHA256SUMS.txt")"
printf '{"mediaType":"application/vnd.dev.sigstore.bundle.v0.3+json"}' >"$T/bundle.json"
gr ATTESTATION_BUNDLE="$T/bundle.json" "$GR" attach v1.0.0 app
{ grep -qxF "gh release upload v1.0.0 --repo acme/app --clobber $A/app.dmg $A/app.zip $A/SHA256SUMS.txt $A/app.sigstore.json" "$T/log" \
    && cmp -s "$T/bundle.json" "$A/app.sigstore.json"; } \
  && pass "the attestation goes up as <name>.sigstore.json, which Scorecard counts as a signature" || bad "attestation upload: $(cat "$T/log")"
gr CREATE_DISCUSSION=true DISCUSSION_CATEGORY=News "$GR" stable v1.0.0
grep -qF -- '--discussion-category News' "$T/log" && pass "stable: the opt-in discussion reaches gh" || bad "no --discussion-category: $(cat "$T/log")"
# The notes with the issues, not the appcast's.
printf '* Open (#489)\n' > /tmp/release-notes.md; printf '* Open (#489)\n' > /tmp/release-notes-pro.md
gr "$GR" stable v1.0.0
grep -qF -- '--notes-file /tmp/release-notes.md' "$T/log" && pass "stable: the release takes the notes with the issues" || bad "stable notes: $(cat "$T/log")"
gr ATTACH_ASSETS=false "$GR" beta
grep -qF -- '--notes-file /tmp/release-notes-pro.md' "$T/log" && pass "beta: so does each product's pre-release" || bad "beta notes: $(cat "$T/log")"
rm -f /tmp/release-notes.md /tmp/release-notes-pro.md

gr ATTACH_ASSETS=true "$GR" beta
is "beta, off: tag, push, create, upload; a product without a tag is skipped" "git tag;git push;gh release create;gh release upload;"
grep -qF -- '--prerelease' "$T/log" && pass "beta: a pre-release" || bad "beta without --prerelease: $(cat "$T/log")"
gr ATTACH_ASSETS=false "$GR" beta
is "beta, off, attach-release-assets false: no upload" "git tag;git push;gh release create;"
gr ATTACH_ASSETS=true TAG_EXISTS=1 "$GR" beta
is "beta, off, re-run: the tag exists, so nothing else runs, as before" ""
gr ATTACH_ASSETS=true DOWNLOADS_FROM_GITHUB=true "$GR" beta
is "beta, on, first run: tag, push, create, upload" "git tag;git push;gh release view;gh release create;gh release upload;"
gr ATTACH_ASSETS=true DOWNLOADS_FROM_GITHUB=true TAG_EXISTS=1 RELEASE_EXISTS=1 "$GR" beta
is "beta, on, re-run: keeps tag and release, uploads again" "gh release view;gh release upload;"
grep -qF -- 'gh release upload pro-v2.0.0-beta.1 --repo acme/app --clobber' "$T/log" && pass "beta re-run: the upload clobbers" || bad "beta upload: $(cat "$T/log")"
gr ATTACH_ASSETS=true DOWNLOADS_FROM_GITHUB=true TAG_EXISTS=1 "$GR" beta
is "beta, on, re-run after a failed create: the tag stays, the pre-release comes" "gh release view;gh release create;gh release upload;"

gr "$GR" beta-tag pro
[ "$OUT" = "pro-v2.0.0-beta.1" ] && pass "a prefixed product's tag comes from products.tsv" || bad "beta-tag pro"
gr "$GR" beta-tag store
err "a product without a tag fails instead of building a URL without one" "no beta tag for product 'store'"
gr "$GR" beta-tag nope
err "an unknown product fails" "no beta tag for product 'nope'"

ZIP="$T/work/artifacts/mac-direct/mac-direct-build-pro-macos-direct/pro.zip"
gr "$GR" download-prefix pro-v2.0.0-beta.1 "$ZIP"
[ "$RC" -eq 0 ] && [ "$OUT" = "https://github.com/acme/app/releases/download/pro-v2.0.0-beta.1/" ] \
  && pass "the prefix names the repo and the tag, alone on stdout" || bad "download-prefix"
case "$OUT" in */) pass "the prefix ends in / (without it the URL silently loses the tag)" ;; *) bad "the prefix lost its trailing slash" ;; esac
grep -qF -- '--retry 5 --retry-all-errors https://github.com/acme/app/releases/download/pro-v2.0.0-beta.1/pro.zip' "$T/log" \
  && grep -qE '^curl -[a-zA-Z]*f[a-zA-Z]* ' "$T/log" \
  && pass "curl asks for that ZIP, retrying a 404 too" || bad "curl arguments: $(cat "$T/log")"
for c in size nosize 404; do
  gr CURL_HEADERS="$T/$c" CURL_RC=$([ "$c" = 404 ] && echo 22 || echo 0) "$GR" download-prefix pro-v2.0.0-beta.1 "$ZIP"
  { [ "$RC" -ne 0 ] && [ -z "$OUT" ] && grep -qF '::error::' /tmp/pd.err; } \
    && pass "the last hop decides ($c): no prefix, no appcast" || bad "download-prefix accepted '$c'"
done
gr "$GR" download-prefix "" "$ZIP"
err "an empty tag fails" "no tag for the download URL"
cd "$ROOT" || exit 1
rm -rf "$T"

echo
echo "== testflight-upload.sh: every app-store leg, with its own key =="
python3 - "$W" <<'PYREL' || FAIL=1
import re, sys
text = open(f"{sys.argv[1]}/distribute-release.yml").read()
job = text[text.index("\n  publish-release:\n"):]
names = re.findall(r"^      - name: (.+)$", job, re.M)
upload, s3 = names.index("Upload to TestFlight (per app-store leg)"), names.index("Upload DMG + ZIP to S3")
bad = [] if upload < s3 else ["a release must upload to TestFlight before anything Direct moves"]
if "(needs.build-ios.result == 'success' || needs.build-mac-store.result == 'success' || needs.build-mac-direct.result == 'success')" not in job[:job.index("    runs-on:")]:
    bad.append("a store-only release must reach publish-release: it needs one successful build, not the Direct one")
steps = {b.splitlines()[0]: b for b in re.split(r"\n      - name: ", job)[1:]}
for n in ("Download mac-direct-build artifacts", "Install AWS CLI", "Upload DMG + ZIP to S3", "Upload Changelog.json to S3"):
    if "if: needs.build-mac-direct.result == 'success'\n" not in steps[n]:
        bad.append(f"'{n}' must not run for a store-only release, which has no AWS secrets")
for b in bad:
    print(f"  FAIL: {b}")
if not bad:
    print("  ok  : a release uploads to TestFlight first, reaches publish without a Direct leg, and runs Direct's steps only with one")
sys.exit(1 if bad else 0)
PYREL
TF="$ROOT/.github/scripts/testflight-upload.sh"
T=$(mktemp -d); mkdir -p "$T/bin" "$T/home"
mkdir -p "$T/work/artifacts/ios/ios-build-a-ios-app-store" "$T/work/artifacts/ios/ios-build-a-tvos-app-store" "$T/work/artifacts/mac-store/mac-store-build-a-macos-app-store"
: > "$T/work/artifacts/ios/ios-build-a-ios-app-store/a.ipa"
: > "$T/work/artifacts/ios/ios-build-a-tvos-app-store/a.ipa"
: > "$T/work/artifacts/mac-store/mac-store-build-a-macos-app-store/a.pkg"
cat > "$T/bin/xcrun" <<'SH'
#!/bin/sh
echo "xcrun $*" >> "$STUB_LOG"
echo "${ALTOOL_SAYS:-UPLOAD SUCCEEDED}"
exit "${ALTOOL_RC:-0}"
SH
chmod +x "$T/bin/xcrun"
tleg() { # platform channel build [distribute] [asc-key] [product]
  printf '{"leg":"%s-%s-%s","platform":"%s","channel":"%s","distribute":%s,"build":"%s","asc-key":"%s"}' "${6:-a}" "$1" "$2" "$1" "$2" "${4:-true}" "$3" "${5:-}"
}
tf() { : > "$T/log"; CAP PATH="$T/bin:$PATH" HOME="$T/home" STUB_LOG="$T/log" ASC_KEY_ID=K ASC_ISSUER_ID=I ASC_KEY_BASE64=a2V5 ASC_KEY_ID_ALT=KA ASC_ISSUER_ID_ALT=IA ASC_KEY_ALT_BASE64=YWx0 "$@" "$TF"; }
types() { grep -oE -- '--type [a-z]+' "$T/log" | cut -d' ' -f2 | tr '\n' ' '; }
IOS=$(tleg ios app-store ios); TV=$(tleg tvos app-store ios); MAS=$(tleg macos app-store mac-store)
cd "$T/work" || exit 1
tf LEGS_JSON="[$IOS,$TV,$MAS,$(tleg macos direct mac-direct),$(tleg ios ad-hoc ios)]"
{ [ "$RC" -eq 0 ] && [ "$(types)" = "ios appletvos macos " ]; } \
  && pass "each app-store leg uploads with its platform's type; Direct and Ad Hoc don't upload" || bad "uploaded: $(types)"
grep -qF -- '--file ./artifacts/mac-store/mac-store-build-a-macos-app-store/a.pkg --apiKey K --apiIssuer I' "$T/log" \
  && pass "a Mac leg uploads its .pkg with the default key" || bad "Mac upload: $(cat "$T/log")"
[ "$(cat "$T/home/.appstoreconnect/private_keys/AuthKey_K.p8")" = "key" ] && pass "altool finds the key where it looks" || bad "no AuthKey_K.p8"
tf LEGS_JSON="[$(tleg ios app-store ios false)]"
{ [ "$RC" -eq 0 ] && [ ! -s "$T/log" ]; } && pass "\"distribute\": false builds without uploading" || bad "a distribute=false leg uploaded"
tf LEGS_JSON="[$(tleg ios app-store ios true alt)]"
grep -qF -- '--apiKey KA --apiIssuer IA' "$T/log" && pass "an \"asc-key\": \"alt\" leg uploads with the *_ALT key" || bad "alt upload: $(cat "$T/log")"
tf ASC_KEY_ID_ALT= ASC_ISSUER_ID_ALT= LEGS_JSON="[$(tleg ios app-store ios true alt)]"
{ [ "$RC" -ne 0 ] && [ ! -s "$T/log" ] && grep -qF '::error::No App Store Connect key for leg a-ios-app-store' <<<"$OUT"; } \
  && pass "an alt leg without the *_ALT key fails, never falls back to the default key" || bad "alt leg without its key"
tf LEGS_JSON="[$(tleg ios app-store ios true '' missing)]"
{ [ "$RC" -ne 0 ] && grep -qF '::error::No .ipa for leg missing-ios-app-store' <<<"$OUT"; } && pass "a missing artifact fails" || bad "missing artifact"
tf LEGS_JSON='not json'
[ "$RC" -ne 0 ] && pass "unreadable legs fail, instead of going green with nothing uploaded" || bad "bad LEGS_JSON passed"
tf ALTOOL_RC=31 ALTOOL_SAYS="ERROR: Redundant Binary Upload (ITMS-90189)" LEGS_JSON="[$IOS,$MAS]"
{ [ "$RC" -eq 0 ] && [ "$(types)" = "ios macos " ]; } && pass "a redundant upload (a re-run) counts as landed and moves on" || bad "ITMS-90189: $(types)"
tf ALTOOL_RC=31 ALTOOL_SAYS="value that has already been used (-19232)" LEGS_JSON="[$IOS,$MAS]"
{ [ "$RC" -ne 0 ] && [ "$(types)" = "ios " ]; } && pass "a rejected upload fails the step at that leg" || bad "-19232: rc=$RC $(types)"
cd "$ROOT" || exit 1
rm -rf "$T"

echo "== build-direct.sh verify-packages: a DMG that won't attach at once =="
BD="$ROOT/.github/scripts/build-direct.sh"
T=$(mktemp -d); mkdir -p "$T/bin" "$T/out" "$T/tmp"
: > "$T/out/App_v1.dmg"; : > "$T/out/App_v1.zip"
cat > "$T/bin/hdiutil" <<'SH'
#!/bin/sh
echo "hdiutil $1" >> "$STUB_LOG"
[ "$1" != attach ] || [ "$(grep -c '^hdiutil attach' "$STUB_LOG")" -gt "$ATTACH_FAILS" ]
SH
printf '#!/bin/sh\necho "$(basename "$0") $*" >> "$STUB_LOG"\n' > "$T/bin/spctl"
for c in codesign ditto sleep; do cp "$T/bin/spctl" "$T/bin/$c"; done
chmod +x "$T/bin/"*
bd() { : > "$T/log"; CAP PATH="$T/bin:$PATH" TMPDIR="$T/tmp" STUB_LOG="$T/log" WORK_DIR="$T/work" OUTPUT_DIR="$T/out" PRODUCT_NAME=App ARTIFACT_LABEL=v1 "$@" bash "$BD" verify-packages; }
attaches() { grep -c '^hdiutil attach' "$T/log"; }
bd ATTACH_FAILS=2
{ [ "$RC" -eq 0 ] && [ "$(attaches)" -eq 3 ] && grep -q '^hdiutil detach' "$T/log"; } \
  && pass "an attach that fails twice mounts on the third try" || bad "attach retry: $(attaches) attaches"
bd ATTACH_FAILS=9
{ [ "$RC" -ne 0 ] && [ "$(attaches)" -eq 5 ] && grep -qF '::error::hdiutil attach failed 5 times' <<<"$OUT"; } \
  && pass "an attach that keeps failing fails the build after 5 tries" || bad "attach give-up: $(attaches) attaches"
rm -rf "$T"

echo
[ $FAIL -eq 0 ] && echo "ALL TESTS PASSED ✅" || { echo "SOME TESTS FAILED ❌"; exit 1; }
