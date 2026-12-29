#!/bin/bash
#
# Removes catalog entries whose Kubernetes object names are not valid RFC 1123
# subdomains (openshift/multiarch-tuning-operator#657).
#
# Background: bundle images built before the naming fix can carry a CSV
# metadata.name containing '+' (e.g. multiarch-tuning-operator.v1.4.1+6ad7ae9).
# OLM can never install such a CSV because Kubernetes rejects '+' in
# metadata.name. Image digests are immutable, so the only catalog-side
# remediation is to drop the unusable channel entry and its olm.bundle block.
# A corrected bundle release is still required to restore the upgrade.
#
# For every fbc-v*/catalog/multiarch-tuning-operator/index.yaml this script:
#   1. finds channel entries ('  - name: ...') that are not RFC 1123 subdomains
#   2. finds olm.bundle object names ('name: ...') that are not RFC 1123
#   3. removes those channel entries (with their replaces:/skips: lines) and
#      the entire ---delimited bundle documents that carry the invalid name
#
# Idempotent: files without invalid names are left byte-for-byte unchanged.
# Does NOT touch image digests or any other content.
#
# Usage: hack/fix-invalid-csv-names.sh [--dry-run]

set -euo pipefail

DRY_RUN=0
[ "${1:-}" = "--dry-run" ] && DRY_RUN=1

# shellcheck source=lib/csv-name.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/csv-name.sh"

shopt -s nullglob
INDEX_FILES=(fbc-v*/catalog/multiarch-tuning-operator/index.yaml)
if [ "${#INDEX_FILES[@]}" -eq 0 ]; then
    echo "Error: no catalog index.yaml files found (run from the fbc branch root)" >&2
    exit 1
fi

changed=0
for index_file in "${INDEX_FILES[@]}"; do
    # Invalid channel entry names (indented '  - name: X' inside olm.channel)
    mapfile -t BAD_CHANNEL < <(awk '
        /^schema: olm.channel$/ { in_channel = 1; next }
        (/^schema: / || /^---$/) && in_channel { exit }
        in_channel && $1 == "-" && $2 == "name:" { print $3 }
    ' "$index_file" | while IFS= read -r n; do
        validate_rfc1123 "$n" || printf '%s\n' "$n"
    done | sort -u)

    # Invalid top-level object names (olm.bundle docs; other schemas use
    # package/channel names that are already plain slugs)
    mapfile -t BAD_OBJECTS < <(awk '/^name: /{print $2}' "$index_file" | while IFS= read -r n; do
        validate_rfc1123 "$n" || printf '%s\n' "$n"
    done | sort -u)

    if [ "${#BAD_CHANNEL[@]}" -eq 0 ] && [ "${#BAD_OBJECTS[@]}" -eq 0 ]; then
        echo "$index_file: OK (no invalid object names)"
        continue
    fi

    echo "$index_file: removing invalid entries: ${BAD_CHANNEL[*]:-} ${BAD_OBJECTS[*]:-}"

    tmp=$(mktemp)

    # Pass 1: drop invalid channel entries. An entry runs from its
    # '  - name:' line through the following more-indented lines
    # (replaces:, skips:, '- ...').
    awk -v bad="$(printf '%s\n' "${BAD_CHANNEL[@]:-}" | sed '/^$/d')" '
        BEGIN { n = split(bad, b, "\n"); for (i = 1; i <= n; i++) badname[b[i]] = 1 }
        /^---$/ { skip = 0; print; next }
        /^  - name: / {
            skip = ($3 in badname)
            if (!skip) print
            next
        }
        skip && /^    / { next }
        { if (!skip) print }
    ' "$index_file" > "$tmp"

    # Pass 2: drop every ---delimited document containing an invalid
    # top-level 'name:' (the olm.bundle blocks).
    if [ "${#BAD_OBJECTS[@]}" -gt 0 ]; then
        bad_obj="$(printf '%s\n' "${BAD_OBJECTS[@]}" | sed '/^$/d')"
        tmp2=$(mktemp)
        awk -v bad="$bad_obj" '
            BEGIN { n = split(bad, b, "\n"); for (i = 1; i <= n; i++) badname[b[i]] = 1 }
            BEGIN { buf = ""; skip = 0 }
            /^---$/ {
                if (!skip && buf != "") printf "%s", buf
                buf = $0 "\n"; skip = 0; next
            }
            { buf = buf $0 "\n" }
            /^name: / && ($2 in badname) { skip = 1 }
            END { if (!skip && buf != "") printf "%s", buf }
        ' "$tmp" > "$tmp2"
        mv "$tmp2" "$tmp"
    fi

    if [ "$DRY_RUN" -eq 1 ]; then
        echo "  (dry-run) would update $index_file"
        rm -f "$tmp"
    else
        mv "$tmp" "$index_file"
        echo "  updated $index_file"
        changed=1
    fi
done

[ "$changed" -eq 1 ] && echo "Done." || echo "Nothing to do."
