#!/usr/bin/env bash
# =============================================================================
# Validate every CloudFormation template in this repo.
#
#   1. cfn-lint (offline, always). Any error or warning fails the run.
#   2. aws cloudformation validate-template (only with --aws). Read-only: it
#      parses the template server-side and creates nothing.
#
# Usage: scripts/validate.sh [--aws] [template ...]
#   No templates given = every *.yaml / *.yml / *.json under cloudformation/.
#
# Install cfn-lint once:  python3 -m venv .venv && .venv/bin/pip install cfn-lint
# The script finds cfn-lint on PATH, or in ./.venv, or via $CFN_LINT.
# =============================================================================
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

USE_AWS=false
TEMPLATES=()
for arg in "$@"; do
    case "$arg" in
        --aws) USE_AWS=true ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
        *) TEMPLATES+=("$arg") ;;
    esac
done

if [[ ${#TEMPLATES[@]} -eq 0 ]]; then
    while IFS= read -r t; do TEMPLATES+=("$t"); done < <(find cloudformation -type f \
        \( -name '*.yaml' -o -name '*.yml' -o -name '*.json' \) | sort)
fi
[[ ${#TEMPLATES[@]} -gt 0 ]] || { echo "ERROR: no templates found" >&2; exit 1; }

CFN_LINT="${CFN_LINT:-}"
if [[ -z "$CFN_LINT" ]]; then
    if command -v cfn-lint >/dev/null 2>&1; then CFN_LINT=cfn-lint
    elif [[ -x .venv/bin/cfn-lint ]]; then CFN_LINT=.venv/bin/cfn-lint
    else
        echo "ERROR: cfn-lint not found. Install it:" >&2
        echo "  python3 -m venv .venv && .venv/bin/pip install cfn-lint" >&2
        exit 1
    fi
fi

echo "cfn-lint $("$CFN_LINT" --version | awk '{print $NF}') over ${#TEMPLATES[@]} template(s)"
"$CFN_LINT" -- "${TEMPLATES[@]}"
echo "cfn-lint: clean"

if [[ "$USE_AWS" == true ]]; then
    REGION="${AWS_REGION:-us-east-1}"
    for t in "${TEMPLATES[@]}"; do
        printf 'validate-template %s ... ' "$t"
        if ! out="$(aws cloudformation validate-template --region "$REGION" \
                --template-body "file://$t" --query 'Capabilities' --output text 2>&1)"; then
            echo FAIL; echo "$out" >&2; exit 1
        fi
        [[ "$out" == "None" || -z "$out" ]] && echo ok || echo "ok (needs: $out)"
    done
fi
