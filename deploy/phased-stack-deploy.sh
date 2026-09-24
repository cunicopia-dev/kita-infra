#!/bin/bash
# =============================================================================
# Phased CloudFormation/SAM stack deployer — generic skeleton.
#
# Pattern extracted from a production deploy.sh (626 lines, 8 phases, ~40 stacks).
# The reusable idea: declare stack groups in dependency order ("name:template:type"),
# name stacks "<prefix>-<name>[-<env]>", support --dry-run and per-category deploys.
#
# Usage: ./phased-stack-deploy.sh <environment> [category] [--dry-run]
#   environment: dev | prod
#   category:    ecr | infra | database | network | data | services | cdn | all
# =============================================================================
set -e

# --- configuration: change these --------------------------------------------
AWS_REGION="us-east-1"
BUCKET_NAME="YOURAPP-cicd"      # S3 bucket used to stage large templates
PREFIX="myapp"                  # stack-name prefix

# --- stack definitions: "stack-name:template-file:type" (type = cf | sam) ---
# Order within and across groups follows CloudFormation ImportValue dependencies.
declare -a ECR_STACKS=(          # one-time setup, rarely redeployed
    # "ecr-api:ecr/ecr-api.yaml:cf"
)
declare -a INFRA_STACKS=(        # no dependencies — can deploy in parallel
    # "sns:templates/sns.yaml:cf"
    # "s3:templates/s3.yaml:cf"
    # "vpc:templates/vpc.yaml:cf"
)
declare -a DATABASE_STACKS=(     # depends on vpc
    # "database:templates/rds.yaml:cf"
)
declare -a NETWORK_STACKS=(      # depends on vpc (+ database for poolers)
    # "bastion:templates/bastion.yaml:cf"
)

# --- logging -----------------------------------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'; NC='\033[0m'
log()     { echo -e "${BLUE}[INFO]${NC} $1"; }
success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $1"; }
error()   { echo -e "${RED}[ERROR]${NC} $1"; }

DRY_RUN=false
ENVIRONMENT="${1:?usage: $0 <dev|prod> [category] [--dry-run]}"
CATEGORY="${2:-all}"
[[ "${3:-}" == "--dry-run" || "${2:-}" == "--dry-run" ]] && DRY_RUN=true
[[ "$CATEGORY" == "--dry-run" ]] && CATEGORY=all

# Stacks whose names carry no environment suffix (account-global resources).
GLOBAL_STACKS="sns s3 acm vpc waf"

validate_template() {  # <template> <type>
    local template="$1" type="$2"
    [[ -f "$template" ]] || { error "template not found: $template"; return 1; }
    if [[ "$type" == "sam" ]]; then
        sam validate -t "$template" --region "$AWS_REGION" >/dev/null || { error "SAM validation failed: $template"; return 1; }
    else
        aws cloudformation validate-template --template-body "file://$template" \
            --region "$AWS_REGION" >/dev/null || { error "CFN validation failed: $template"; return 1; }
    fi
}

deploy_cf_stack() {  # <name> <template> <env>
    local stack_name="$1" template_file="$2" environment="$3"
    local full_stack_name="${PREFIX}-${stack_name}-${environment}"
    if [[ " $GLOBAL_STACKS " == *" $stack_name "* ]]; then
        full_stack_name="${PREFIX}-${stack_name}"
    fi
    log "Deploying CloudFormation: $full_stack_name ($template_file)"
    [[ "$DRY_RUN" == true ]] && { warn "[DRY-RUN] would deploy: $full_stack_name"; return 0; }
    # Pass Environment only to templates that declare it: CloudFormation
    # rejects overrides for undeclared parameters (vpc.yaml has none).
    local overrides=()
    grep -qE '^  Environment:' "$template_file" && overrides=(--parameter-overrides Environment="$environment")
    # --s3-bucket stages the template in S3; required over the 51,200-byte
    # direct-upload limit, harmless below it.
    aws cloudformation deploy \
        --template-file "$template_file" \
        --stack-name "$full_stack_name" \
        --s3-bucket "$BUCKET_NAME" \
        --s3-prefix "cf-templates" \
        "${overrides[@]}" \
        --capabilities CAPABILITY_NAMED_IAM \
        --no-fail-on-empty-changeset \
        --region "$AWS_REGION" \
        && success "Deployed: $full_stack_name" \
        || { error "Failed: $full_stack_name"; return 1; }
}

deploy_sam_stack() {  # <name> <template> <env>
    local stack_name="$1" template_file="$2" environment="$3"
    local full_stack_name="${PREFIX}-${stack_name}-${environment}"
    log "Building SAM: $full_stack_name ($template_file)"
    [[ "$DRY_RUN" == true ]] && { warn "[DRY-RUN] would build+deploy: $full_stack_name"; return 0; }
    sam build -t "$template_file" || { error "SAM build failed: $template_file"; return 1; }
    sam deploy \
        --template-file .aws-sam/build/template.yaml \
        --stack-name "$full_stack_name" \
        --s3-bucket "$BUCKET_NAME" \
        --s3-prefix "$stack_name" \
        --parameter-overrides Environment="$environment" \
        --capabilities CAPABILITY_NAMED_IAM \
        --resolve-image-repos \
        --no-fail-on-empty-changeset \
        --region "$AWS_REGION" \
        && success "Deployed: $full_stack_name" \
        || { error "Failed: $full_stack_name"; return 1; }
}

deploy_stack() {  # <"name:template:type"> <env>
    local entry="$1" environment="$2" name template type
    IFS=':' read -r name template type <<< "$entry"
    validate_template "$template" "$type" || return 1
    if [[ "$type" == "sam" ]]; then deploy_sam_stack "$name" "$template" "$environment";
    else                            deploy_cf_stack  "$name" "$template" "$environment"; fi
}

deploy_group() {  # <array-name> <env>
    local -n stacks="$1"; local environment="$2" failed=0
    for entry in "${stacks[@]}"; do deploy_stack "$entry" "$environment" || failed=1; done
    return $failed
}

main() {
    local groups=()
    case "$CATEGORY" in
        ecr)      groups=(ECR_STACKS) ;;
        infra)    groups=(INFRA_STACKS) ;;
        database) groups=(DATABASE_STACKS) ;;
        network)  groups=(NETWORK_STACKS) ;;
        all)      groups=(ECR_STACKS INFRA_STACKS DATABASE_STACKS NETWORK_STACKS) ;;
        *) error "unknown category: $CATEGORY"; exit 2 ;;
    esac
    for g in "${groups[@]}"; do deploy_group "$g" "$ENVIRONMENT"; done
}

main
