#!/bin/bash
# Build a Docker image and push it to the ECR repository created by
# ../cloudformation/ecr-repo.yaml (named <ProjectPrefix>-<ProjectName>-<Environment>).
#
# Usage: REPO_NAME=myapp-web ./push-to-ecr.sh
#   REPO_NAME    required; <ProjectPrefix>-<ProjectName>, lowercase
#   ENVIRONMENT  default dev  (the repo is $REPO_NAME-$ENVIRONMENT)
#   AWS_REGION   default us-east-1
#   DOCKERFILE   default Dockerfile.webapp
set -euo pipefail

REPO_NAME="${REPO_NAME:-}"
ENVIRONMENT="${ENVIRONMENT:-dev}"
AWS_REGION="${AWS_REGION:-us-east-1}"
DOCKERFILE="${DOCKERFILE:-Dockerfile.webapp}"

[[ -n "$REPO_NAME" ]] || { echo "ERROR: set REPO_NAME (e.g. myapp-web)" >&2; exit 2; }
[[ "$REPO_NAME" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]] \
    || { echo "ERROR: REPO_NAME='$REPO_NAME' must be lowercase (ECR rule)" >&2; exit 2; }
[[ -f "$DOCKERFILE" ]] || { echo "ERROR: $DOCKERFILE not found (set DOCKERFILE)" >&2; exit 2; }

AWS_ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text)" \
    || { echo "ERROR: failed to get AWS account ID. Log in to the AWS CLI first." >&2; exit 1; }

REGISTRY="$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com"
REPO_URI="$REGISTRY/$REPO_NAME-$ENVIRONMENT"

echo "=== Building and pushing $REPO_URI:latest ==="
aws ecr get-login-password --region "$AWS_REGION" \
    | docker login --username AWS --password-stdin "$REGISTRY"
docker build -f "$DOCKERFILE" -t "$REPO_URI:latest" .
docker push "$REPO_URI:latest"

echo "Done. Image pushed to: $REPO_URI:latest"
