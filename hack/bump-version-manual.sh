#!/bin/bash

set -e

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=lib/csv-name.sh
. "$REPO_ROOT/hack/lib/csv-name.sh"

# Accept version as first argument, fall back to VERSION env var, or show usage
if [ -n "$1" ]; then
    VERSION="$1"
elif [ -z "$VERSION" ]; then
    echo "Usage: $0 <version>"
    echo "  or set VERSION environment variable"
    echo "Example: $0 1.2.1"
    exit 1
fi

# spec.version keeps the full semver (including +build metadata). Kubernetes
# object names must be RFC 1123 subdomains, so '+' is not allowed there; the
# CSV/object name uses the '-' mapping from hack/lib/csv-name.sh instead
# (openshift/multiarch-tuning-operator#657).
if ! validate_semver "$VERSION"; then
    echo "❌ ERROR: '$VERSION' is not a valid semantic version (expected X.Y.Z[-prerelease][+build])"
    exit 1
fi

if ! CSV_NAME=$(csv_object_name "$VERSION"); then
    echo "❌ ERROR: cannot derive a valid Kubernetes CSV name from version '$VERSION'"
    exit 1
fi
echo "CSV/object name: $CSV_NAME (spec.version stays: $VERSION)"

echo "Bumping version to: $VERSION"

# Extract major.minor version for CPE label (e.g., 1.3.4 -> 1.3)
MAJOR_MINOR=$(echo "$VERSION" | sed -E 's/^([0-9]+\.[0-9]+).*/\1/')
echo "CPE version (major.minor): $MAJOR_MINOR"

yq -i ".spec.version=\"${VERSION}\"" config/manifests/bases/multiarch-tuning-operator.clusterserviceversion.yaml
yq -i ".metadata.name=\"${CSV_NAME}\"" config/manifests/bases/multiarch-tuning-operator.clusterserviceversion.yaml
yq -i ".spec.startingCSV=\"${CSV_NAME}\"" deploy/base/operators.coreos.com/subscriptions/openshift-multiarch-tuning-operator/subscription.yaml
yq eval-all -i "(select(.schema==\"olm.channel\").entries[0].name)=\"${CSV_NAME}\"" index.base.yaml


if [[ "$(uname)" == "Darwin" ]]; then
    # macOS BSD sed
    sed -i '' "s/^LABEL release=.*/LABEL release=\"${VERSION}\"/" Dockerfile
    sed -i '' "s/^LABEL version=.*/LABEL version=\"${VERSION}\"/" Dockerfile
    sed -i '' "s/^LABEL cpe=.*/LABEL cpe=\"cpe:\/a:redhat:multiarch_tuning_operator:${MAJOR_MINOR}::el9\"/" Dockerfile
    sed -i '' "s/^LABEL cpe=.*/LABEL cpe=\"cpe:\/a:redhat:multiarch_tuning_operator:${MAJOR_MINOR}::el9\"/" bundle.Dockerfile
    sed -i '' "s/^VERSION ?= .*/VERSION ?= ${VERSION}/" Makefile
else
    # Linux GNU sed
    sed -i "s/^LABEL release=.*/LABEL release=\"${VERSION}\"/" Dockerfile
    sed -i "s/^LABEL version=.*/LABEL version=\"${VERSION}\"/" Dockerfile
    sed -i "s/^LABEL cpe=.*/LABEL cpe=\"cpe:\/a:redhat:multiarch_tuning_operator:${MAJOR_MINOR}::el9\"/" Dockerfile
    sed -i "s/^LABEL cpe=.*/LABEL cpe=\"cpe:\/a:redhat:multiarch_tuning_operator:${MAJOR_MINOR}::el9\"/" bundle.Dockerfile
    sed -i "s/^VERSION ?= .*/VERSION ?= ${VERSION}/" Makefile
fi

echo "make bundle"
make bundle

# Reject invalid CSV names and cross-artifact inconsistencies before the
# release artifacts are considered publishable (openshift/multiarch-tuning-operator#657).
hack/validate-release-names.sh
