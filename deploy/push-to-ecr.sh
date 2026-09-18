#!/bin/bash

# Exit on error
set -e

# Hardcoded values - change these to match your setup
REPO_NAME="APP_NAME_PLACEHOLDER  # e.g. myapp-web"
ENVIRONMENT="dev"
AWS_REGION="us-east-1"

# Get AWS account ID
AWS_ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)

if [ $? -ne 0 ]; then
    echo "Error: Failed to get AWS account ID. Make sure you're logged in to AWS CLI"
    exit 1
fi

# Full repository URI
REPO_URI="$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com/$REPO_NAME-$ENVIRONMENT"

echo "=== Building and pushing Docker image ==="

# Authenticate Docker to ECR
aws ecr get-login-password --region $AWS_REGION | docker login --username AWS --password-stdin $AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com

# Build and push with latest tag
docker build -f Dockerfile.webapp -t $REPO_URI:latest .
docker push $REPO_URI:latest

echo "✅ Done! Image pushed to: $REPO_URI:l"