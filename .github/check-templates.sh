#!/usr/bin/env bash
#
# Fails if any committed template could be deployed as it stands.
#
# A stack launched from our public AMIs breaks when we delete those AMIs, so the
# only deployable templates are the ones generate-cf.sh writes, which use copies
# in the customer's own account. Those are gitignored and must never be committed.
#
# Run by CI and by the fatp release process. Usage: .github/check-templates.sh

set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

# mappings/ holds the source AMI ids that generate-cf.sh copies from.
RC=0
BAD=$(git grep -nE '^[[:space:]]*"?Mappings"?[[:space:]]*:|ami-[0-9a-f]{8,17}' -- \
    '*.yaml' '*.yml' '*.json' '*.template' ':!mappings/') || RC=$?

# git grep: 0 = found something, 1 = clean, anything else = the check itself broke
if [ $RC -gt 1 ]; then
    echo "ERROR: git grep failed ($RC)"
    exit 1
fi
if [ $RC -eq 0 ]; then
    echo "ERROR: committed templates must not contain AMI ids or a Mappings section:"
    echo "$BAD"
    echo ""
    echo "Only generate-cf.sh may produce a deployable template, and its output is not committed."
    exit 1
fi
echo "OK: no committed template is deployable"
