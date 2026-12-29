#!/bin/bash
#
# Validates that every Kubernetes-facing name derived from the project version
# is a legal RFC 1123 subdomain and consistent across release artifacts
# (openshift/multiarch-tuning-operator#657).
#
# Checked artifacts:
#   - config/manifests/bases/*.clusterserviceversion.yaml   (metadata.name, spec.version)
#   - bundle/manifests/*.clusterserviceversion.yaml         (same)
#   - deploy/**/subscription.yaml                           (spec.startingCSV)
#   - index.base.yaml                                       (olm.channel entry names)
#
# Rules:
#   1. CSV metadata.name must equal csv_object_name(spec.version), i.e. the
#      semver with '+' replaced by '-' (see hack/lib/csv-name.sh).
#   2. Every object name must be a valid RFC 1123 subdomain.
#   3. All CSVs and the subscription must agree on a single name/version pair.
#   4. Channel entry names must be valid, unique, and the head entry must match
#      the CSV name.
#   5. No two distinct spec.versions may map to the same object name.
#
# Exit status is non-zero on the first class of failure; all problems are
# reported before exiting.

set -uo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=lib/csv-name.sh
. "$REPO_ROOT/hack/lib/csv-name.sh"

FAILED=0
err() { echo "ERROR: $*" >&2; FAILED=1; }

# csv_field <file> <field-regex>
# Prints the first '<field-regex>' line's value (text after the first ': ') in
# a CSV manifest. metadata.name and spec.version are the only two-space
# indented scalar fields in these files.
csv_field() {
    awk -v re="$2" '$0 ~ re { sub(/^[^:]*: */, ""); print; exit }' "$1"
}

CSV_NAME=""
CSV_VERSION=""

# ── CSV manifests ────────────────────────────────────────────────────────────
shopt -s nullglob
CSV_FILES=(config/manifests/bases/*.clusterserviceversion.yaml
           bundle/manifests/*.clusterserviceversion.yaml)
if [ "${#CSV_FILES[@]}" -eq 0 ]; then
    err "no ClusterServiceVersion manifests found"
fi

for csv in "${CSV_FILES[@]}"; do
    name="$(csv_field "$csv" '^  name: ')"
    version="$(csv_field "$csv" '^  version: ')"

    if [ -z "$name" ] || [ -z "$version" ]; then
        err "$csv: could not extract metadata.name/spec.version"
        continue
    fi

    if ! validate_semver "$version"; then
        err "$csv: spec.version '$version' is not valid semver"
        continue
    fi

    expected="$(csv_object_name "$version")"
    if [ "$name" != "$expected" ]; then
        err "$csv: metadata.name '$name' does not match expected '$expected' for spec.version '$version'"
    fi
    if ! validate_rfc1123 "$name"; then
        err "$csv: metadata.name '$name' is not a valid RFC 1123 subdomain"
    fi

    if [ -z "$CSV_NAME" ]; then
        CSV_NAME="$name"
        CSV_VERSION="$version"
    elif [ "$name" != "$CSV_NAME" ] || [ "$version" != "$CSV_VERSION" ]; then
        err "$csv: name/version '$name'/'$version' disagrees with '$CSV_NAME'/'$CSV_VERSION'"
    fi
done

# ── Subscription startingCSV ────────────────────────────────────────────────
for sub in deploy/base/operators.coreos.com/subscriptions/*/subscription.yaml; do
    [ -e "$sub" ] || continue
    starting="$(awk '/startingCSV:/{sub(/^[^:]*: */,""); print; exit}' "$sub")"
    if [ -z "$starting" ]; then
        err "$sub: no spec.startingCSV found"
    elif [ -n "$CSV_NAME" ] && [ "$starting" != "$CSV_NAME" ]; then
        err "$sub: startingCSV '$starting' does not match CSV name '$CSV_NAME'"
    elif ! validate_rfc1123 "$starting"; then
        err "$sub: startingCSV '$starting' is not a valid RFC 1123 subdomain"
    fi
done

# ── index.base.yaml channel entries ─────────────────────────────────────────
if [ -f index.base.yaml ]; then
    entry_names="$(awk '
        /^schema: olm.channel$/ { in_channel = 1; next }
        (/^schema: / || /^---$/) && in_channel { exit }
        in_channel && $1 == "-" && $2 == "name:" { print $3 }
    ' index.base.yaml)"

    if [ -z "$entry_names" ]; then
        err "index.base.yaml: no olm.channel entries found"
    else
        dupes="$(printf '%s\n' "$entry_names" | sort | uniq -d)"
        if [ -n "$dupes" ]; then
            err "index.base.yaml: duplicate channel entry names: $(echo "$dupes" | tr '\n' ' ')"
        fi
        while IFS= read -r ename; do
            [ -n "$ename" ] || continue
            if ! validate_rfc1123 "$ename"; then
                err "index.base.yaml: channel entry '$ename' is not a valid RFC 1123 subdomain"
            fi
        done <<< "$entry_names"

        head_entry="$(printf '%s\n' "$entry_names" | head -1)"
        if [ -n "$CSV_NAME" ] && [ "$head_entry" != "$CSV_NAME" ]; then
            err "index.base.yaml: head channel entry '$head_entry' does not match CSV name '$CSV_NAME'"
        fi
    fi
fi

# ── Name-collision detection ────────────────────────────────────────────────
# Two different spec.versions producing the same object name is a collision;
# only one of them may ever be published.
if [ -n "$CSV_VERSION" ]; then
    csv_suffix="$(csv_name_suffix "$CSV_VERSION")"
    # Any other semver-looking token in the artifacts that maps to the same
    # suffix but differs from spec.version indicates a collision.
    for other in $(grep -rhoE 'version: [0-9]+\.[0-9]+\.[0-9]+([-+][0-9A-Za-z.-]+)?' \
            config/manifests bundle/manifests deploy index.base.yaml 2>/dev/null \
            | awk '{print $2}' | sort -u); do
        if [ "$other" != "$CSV_VERSION" ] && csv_name_conflicts_with "$CSV_VERSION" "$other"; then
            err "version '$other' collides with '$CSV_VERSION' on object name suffix '$csv_suffix'"
        fi
    done
fi

if [ "$FAILED" -ne 0 ]; then
    echo "Release name validation FAILED" >&2
    exit 1
fi
echo "Release name validation passed (CSV name: ${CSV_NAME:-n/a}, version: ${CSV_VERSION:-n/a})"
