#!/bin/bash
#
# Fixture-based tests for the release naming helpers (issue #657):
#   - hack/lib/csv-name.sh
#   - hack/bump-version.sh
#   - hack/validate-release-names.sh
#
# Covers stable versions, +build metadata, prerelease+build versions,
# cross-artifact naming consistency, upgrade-chain entries, duplicate/collision
# detection, invalid CSV name rejection, and idempotent reruns.
#
# Run with: make test-release-names   (or: bash hack/tests/test-release-names.sh)

set -u

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PASS=0
FAIL=0
WORK=""
OUT=$(mktemp)

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); echo "  FAIL: $1"; [ -s "$OUT" ] && sed 's/^/    /' "$OUT"; }

# shellcheck source=../lib/csv-name.sh
. "$REPO_ROOT/hack/lib/csv-name.sh"

setup_fixture() {
    WORK=$(mktemp -d)
    mkdir -p "$WORK/hack/lib" \
             "$WORK/config/manifests/bases" \
             "$WORK/bundle/manifests" \
             "$WORK/bundle/metadata" \
             "$WORK/deploy/base/operators.coreos.com/subscriptions/openshift-multiarch-tuning-operator"
    cp "$REPO_ROOT"/hack/lib/csv-name.sh "$WORK/hack/lib/"
    cp "$REPO_ROOT"/hack/bump-version.sh "$WORK/hack/"
    cp "$REPO_ROOT"/hack/validate-release-names.sh "$WORK/hack/"

    printf 'VERSION ?= 1.4.1\n' > "$WORK/Makefile"
    printf 'FROM scratch\nLABEL release="1.4.1"\nLABEL version="1.4.1"\nLABEL cpe="cpe:/a:redhat:multiarch_tuning_operator:1.4::el9"\n' > "$WORK/Dockerfile"
    printf 'FROM scratch\nLABEL release="1.4.1"\nLABEL version="1.4.1"\nLABEL cpe="cpe:/a:redhat:multiarch_tuning_operator:1.4::el9"\n' > "$WORK/bundle.Dockerfile"
    printf 'operators.operatorframework.io.bundle.channels.v1: stable\n' > "$WORK/bundle/metadata/annotations.yaml"

    for f in "$WORK/config/manifests/bases/multiarch-tuning-operator.clusterserviceversion.yaml" \
             "$WORK/bundle/manifests/multiarch-tuning-operator.clusterserviceversion.yaml"; do
        cat > "$f" <<'EOF'
apiVersion: operators.coreos.com/v1alpha1
kind: ClusterServiceVersion
metadata:
  name: multiarch-tuning-operator.v1.4.1
spec:
  displayName: Multiarch Tuning Operator
  version: 1.4.1
EOF
    done

    cat > "$WORK/deploy/base/operators.coreos.com/subscriptions/openshift-multiarch-tuning-operator/subscription.yaml" <<'EOF'
apiVersion: operators.coreos.com/v1alpha1
kind: Subscription
metadata:
  name: openshift-multiarch-tuning-operator
spec:
  channel: stable
  name: multiarch-tuning-operator
  startingCSV: multiarch-tuning-operator.v1.4.1
EOF

    cat > "$WORK/index.base.yaml" <<'EOF'
schema: olm.channel
package: multiarch-tuning-operator
name: main
entries:
  - name: multiarch-tuning-operator.v1.4.1
EOF
}

run() { (cd "$WORK" && bash "$@") > "$OUT" 2>&1; }
run_ok() { local d="$1"; shift; if run "$@"; then pass "$d"; else fail "$d"; fi; }
run_fail() { local d="$1"; shift; if run "$@"; then fail "$d (unexpectedly succeeded)"; else pass "$d"; fi; }
contains() { local f="$1" p="$2" d="$3"; if grep -q "$p" "$WORK/$f"; then pass "$d"; else fail "$d"; fi; }

CSV=config/manifests/bases/multiarch-tuning-operator.clusterserviceversion.yaml
BCSV=bundle/manifests/multiarch-tuning-operator.clusterserviceversion.yaml
SUB=deploy/base/operators.coreos.com/subscriptions/openshift-multiarch-tuning-operator/subscription.yaml
IDX=index.base.yaml

echo "── csv-name.sh helpers ──"

[ "$(csv_object_name 1.4.1)" = "multiarch-tuning-operator.v1.4.1" ] \
    && pass "stable version maps to plain name" || fail "stable version maps to plain name"
[ "$(csv_object_name 1.4.1+6ad7ae9)" = "multiarch-tuning-operator.v1.4.1-6ad7ae9" ] \
    && pass "build metadata '+' maps to '-'" || fail "build metadata '+' maps to '-'"
[ "$(csv_object_name 1.4.2-rc.1+abc1234)" = "multiarch-tuning-operator.v1.4.2-rc.1-abc1234" ] \
    && pass "prerelease+build maps both separators" || fail "prerelease+build maps both separators"
csv_name_conflicts_with 1.4.1+abc 1.4.1-abc \
    && pass "collision: 1.4.1+abc vs 1.4.1-abc detected" || fail "collision: 1.4.1+abc vs 1.4.1-abc detected"
! csv_name_conflicts_with 1.4.1+abc 1.4.1+abd \
    && pass "distinct build metadata does not collide" || fail "distinct build metadata does not collide"
! csv_name_conflicts_with 1.4.1 1.4.1 \
    && pass "identical versions are not a collision" || fail "identical versions are not a collision"
! csv_object_name "1.4.1+ABC" 2>/dev/null \
    && pass "uppercase build metadata rejected (invalid RFC 1123)" || fail "uppercase build metadata rejected"
! csv_object_name "1.4" 2>/dev/null \
    && pass "non-semver rejected" || fail "non-semver rejected"
! validate_rfc1123 "multiarch-tuning-operator.v1.4.1+6ad7ae9" \
    && pass "RFC 1123 rejects '+' names" || fail "RFC 1123 rejects '+' names"
validate_rfc1123 "multiarch-tuning-operator.v1.4.1-6ad7ae9" \
    && pass "RFC 1123 accepts '-' names" || fail "RFC 1123 accepts '-' names"

echo "── bump-version.sh: stable version ──"

setup_fixture
run_ok "bump to stable 1.4.1" hack/bump-version.sh 1.4.1
contains "$CSV" "  version: 1.4.1" "spec.version is 1.4.1"
contains "$CSV" "  name: multiarch-tuning-operator.v1.4.1" "CSV name is v1.4.1"
contains "$BCSV" "  name: multiarch-tuning-operator.v1.4.1" "bundle CSV name matches"
contains "$SUB" "startingCSV: multiarch-tuning-operator.v1.4.1" "startingCSV matches"
contains "$IDX" "  - name: multiarch-tuning-operator.v1.4.1" "channel entry matches"

echo "── bump-version.sh: build metadata version ──"

setup_fixture
run_ok "bump to 1.4.1+6ad7ae9" hack/bump-version.sh 1.4.1+6ad7ae9
contains "$CSV" "  version: 1.4.1+6ad7ae9" "spec.version keeps +build metadata"
contains "$CSV" "  name: multiarch-tuning-operator.v1.4.1-6ad7ae9" "CSV name uses '-' mapping"
! grep -q "v1.4.1+6ad7ae9" "$WORK/$CSV" && pass "no '+' remains in CSV name" || fail "no '+' remains in CSV name"
contains "$BCSV" "  version: 1.4.1+6ad7ae9" "bundle spec.version keeps +build"
contains "$BCSV" "  name: multiarch-tuning-operator.v1.4.1-6ad7ae9" "bundle CSV name uses '-'"
contains "$SUB" "startingCSV: multiarch-tuning-operator.v1.4.1-6ad7ae9" "startingCSV uses '-'"
contains "$IDX" "  - name: multiarch-tuning-operator.v1.4.1-6ad7ae9" "channel entry uses '-'"
contains "Makefile" "VERSION ?= 1.4.1+6ad7ae9" "Makefile keeps full semver"
contains "Dockerfile" 'LABEL release="1.4.1+6ad7ae9"' "image labels keep full semver"
run_ok "validate-release-names passes after bump" hack/validate-release-names.sh

echo "── bump-version.sh: prerelease+build version ──"

setup_fixture
run_ok "bump to 1.4.2-rc.1+abc1234" hack/bump-version.sh 1.4.2-rc.1+abc1234
contains "$CSV" "  version: 1.4.2-rc.1+abc1234" "spec.version keeps prerelease+build"
contains "$CSV" "  name: multiarch-tuning-operator.v1.4.2-rc.1-abc1234" "CSV name maps both separators"
contains "$SUB" "startingCSV: multiarch-tuning-operator.v1.4.2-rc.1-abc1234" "startingCSV consistent"

echo "── upgrade chain entries stay valid ──"

setup_fixture
run_ok "bump to 1.4.1+6ad7ae9 for chain test" hack/bump-version.sh 1.4.1+6ad7ae9
cat > "$WORK/$IDX" <<'EOF'
schema: olm.channel
package: multiarch-tuning-operator
name: main
entries:
  - name: multiarch-tuning-operator.v1.4.1-6ad7ae9
    replaces: multiarch-tuning-operator.v1.4.1
  - name: multiarch-tuning-operator.v1.4.1
    replaces: multiarch-tuning-operator.v1.4.0
EOF
run_ok "validate accepts patch chain with '-' names" hack/validate-release-names.sh

echo "── collision and invalid-name rejection ──"

setup_fixture
# Simulate a catalog-side collision artifact: bundle CSV bound to a name that
# a DIFFERENT semver would also produce.
sed -i 's/  version: 1.4.1/  version: 1.4.1-6ad7ae9/' "$WORK/$BCSV"
run_fail "validate rejects name/version mismatch (collision shape)" hack/validate-release-names.sh

setup_fixture
# Duplicate channel entries must be rejected.
cat > "$WORK/$IDX" <<'EOF'
schema: olm.channel
package: multiarch-tuning-operator
name: main
entries:
  - name: multiarch-tuning-operator.v1.4.1
  - name: multiarch-tuning-operator.v1.4.1
EOF
run_fail "validate rejects duplicate channel entries" hack/validate-release-names.sh

setup_fixture
# A '+' in a committed CSV name must be rejected outright.
sed -i 's/name: multiarch-tuning-operator.v1.4.1/name: multiarch-tuning-operator.v1.4.1+6ad7ae9/' "$WORK/$CSV"
run_fail "validate rejects invalid '+' CSV name" hack/validate-release-names.sh

setup_fixture
# startingCSV drift must be rejected.
sed -i 's/startingCSV: .*/startingCSV: multiarch-tuning-operator.v9.9.9/' "$WORK/$SUB"
run_fail "validate rejects startingCSV mismatch" hack/validate-release-names.sh

setup_fixture
run_fail "bump rejects non-semver version" hack/bump-version.sh notaversion
run_fail "bump rejects uppercase build metadata (invalid object name)" hack/bump-version.sh 1.4.1+ABC1234

echo "── idempotent reruns ──"

setup_fixture
run_ok "first bump to 1.4.1+6ad7ae9" hack/bump-version.sh 1.4.1+6ad7ae9
( cd "$WORK" && find config bundle deploy index.base.yaml Makefile Dockerfile bundle.Dockerfile -type f | sort | xargs sha256sum ) > "$OUT.state1"
run_ok "second identical bump succeeds" hack/bump-version.sh 1.4.1+6ad7ae9
( cd "$WORK" && find config bundle deploy index.base.yaml Makefile Dockerfile bundle.Dockerfile -type f | sort | xargs sha256sum ) > "$OUT.state2"
if cmp -s "$OUT.state1" "$OUT.state2"; then
    pass "rerun produces identical artifacts"
else
    fail "rerun produces identical artifacts"
fi

echo ""
echo "Results: $PASS passed, $FAIL failed"

[ -n "$WORK" ] && rm -rf "$WORK"
rm -f "$OUT" "$OUT.state1" "$OUT.state2"
(( FAIL > 0 )) && exit 1
exit 0
