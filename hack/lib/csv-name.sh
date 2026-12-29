#!/bin/bash
#
# Shared helpers for deriving Kubernetes-compatible CSV/object names from
# semantic versions (openshift/multiarch-tuning-operator#657).
#
# spec.version keeps the full semver, including +build metadata, which is valid
# semver. Kubernetes object names (CSV metadata.name, channel entry names,
# startingCSV, ...) must be RFC 1123 subdomains, where '+' is not allowed.
#
# Convention: the object-name suffix is the semver with every '+' replaced by
# '-':
#
#   1.4.1           -> multiarch-tuning-operator.v1.4.1
#   1.4.1+6ad7ae9   -> multiarch-tuning-operator.v1.4.1-6ad7ae9
#   1.4.1-rc.1+abc  -> multiarch-tuning-operator.v1.4.1-rc.1-abc
#
# NOTE: this mapping is not injective. Distinct semvers can produce the same
# object name (e.g. 1.4.1+abc and 1.4.1-abc). Callers that add entries to a
# shared namespace (catalog channel graphs) MUST run a collision check such as
# csv_name_conflicts_with before publishing.

CSV_NAME_PREFIX="multiarch-tuning-operator.v"

# Semver 2.0.0 core plus optional -prerelease and +build, restricted to the
# characters that can survive the '+'->'-' object-name mapping.
CSV_SEMVER_RE='^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?(\+[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$'

# RFC 1123 subdomain: lowercase alphanumerics, '-' or '.', <= 253 chars.
RFC1123_RE='^[a-z0-9]([-a-z0-9.]*[a-z0-9])?$'

# csv_name_suffix <semver>
# Prints the object-name suffix for a semantic version ('+' -> '-').
csv_name_suffix() {
    printf '%s' "${1//+/-}"
}

# validate_semver <version>
# Returns 0 when <version> is a valid semver 2.0.0 version.
validate_semver() {
    [[ "$1" =~ $CSV_SEMVER_RE ]]
}

# validate_rfc1123 <name>
# Returns 0 when <name> is a valid RFC 1123 subdomain (Kubernetes object name).
validate_rfc1123() {
    [[ "$1" =~ $RFC1123_RE ]] && [ "${#1}" -le 253 ]
}

# csv_object_name <semver>
# Prints the Kubernetes-compatible object name for <semver>
# (e.g. multiarch-tuning-operator.v1.4.1-6ad7ae9). Returns 1 when the version
# is not valid semver or the resulting name is not a valid RFC 1123 subdomain.
csv_object_name() {
    local version="$1" name
    validate_semver "$version" || return 1
    name="${CSV_NAME_PREFIX}$(csv_name_suffix "$version")"
    validate_rfc1123 "$name" || return 1
    printf '%s' "$name"
}

# csv_name_conflicts_with <semver-a> <semver-b>
# Returns 0 when two DIFFERENT semvers map to the same object name, i.e. the
# mapping collided and only one of them may be published.
csv_name_conflicts_with() {
    local a="$1" b="$2"
    [ "$a" != "$b" ] || return 1
    [ "$(csv_name_suffix "$a")" = "$(csv_name_suffix "$b")" ]
}
