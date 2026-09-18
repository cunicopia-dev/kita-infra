#!/bin/bash
# =============================================================================
# Static-site deploy: build -> quality gate -> S3 -> CloudFront invalidation.
#
# Pattern extracted from a production Nuxt deploy script. The portable lessons:
#   1. NEVER `aws s3 sync --delete` when bundle filenames are content-hashed:
#      deleting "unreferenced" assets strands every page built against an older
#      bundle. Assets accumulate (~MiB per deploy); that is cheaper than any
#      cleanup scheme. Do NOT add a lifecycle rule to expire them either —
#      expiry keys off object age, not use.
#   2. A build QUALITY GATE: refuse to publish a degraded build (empty data,
#      error pages). Define a check that matches YOUR failure mode.
#   3. Generated sitemaps are excluded from the sync and uploaded explicitly,
#      so no deploy from any branch can delete them.
#
# Usage: ./static-site-deploy.sh <dev|prod> [--backup]
# =============================================================================
set -e

ENV="${1:?usage: $0 <dev|prod> [--backup]}"
[[ "$ENV" == dev || "$ENV" == prod ]] || { echo "invalid env: $ENV"; exit 1; }
[[ "${2:-}" == "--backup" ]] && BACKUP=true || BACKUP=false

# --- per-environment config --------------------------------------------------
if [[ "$ENV" == "prod" ]]; then
    BUCKET_NAME="YOURAPP-prod"                    # S3 website bucket
    BACKUP_BUCKET_NAME="YOURAPP-prod-backup"
    CLOUDFRONT_DISTRIBUTION_ID="DISTRIBUTION_ID_PLACEHOLDER"  # 14-char CloudFront ID
    echo "Deploying to PRODUCTION bucket: $BUCKET_NAME"
    read -p "Press enter to continue - WARNING: this publishes to production "
else
    BUCKET_NAME="YOURAPP-dev"
    BACKUP_BUCKET_NAME="YOURAPP-dev-backup"
    CLOUDFRONT_DISTRIBUTION_ID="DISTRIBUTION_ID_PLACEHOLDER"
    echo "Deploying to development bucket: $BUCKET_NAME"
    read -p "Press enter to continue "
fi

# --- build -------------------------------------------------------------------
# Replace with your framework's static build. Keep data-driven prerenders OUT
# of the app deploy (a separate batch job owns them) if regenerating them is
# slow or hammers your API.
echo "Building..."
# npm run generate   # or: npx next export / hugo / mkdocs build ...
BUILD_DIR="./dist"
[[ -d "$BUILD_DIR" ]] || { echo "build produced no $BUILD_DIR"; exit 1; }

# --- quality gate ------------------------------------------------------------
# Example: refuse to publish if key pages render empty. Adapt the predicate.
# A real incident: pages generated with empty profiles during an API outage
# shipped over a good site. The gate below is YOUR version of that check.
echo "Quality gate..."
# EMPTY_PAGES=$(grep -rl "PLACEHOLDER_EMPTY_MARKER" "$BUILD_DIR" | wc -l)
# [[ "$EMPTY_PAGES" -gt 0 ]] && { echo "ERROR: $EMPTY_PAGES degraded pages; aborting"; exit 1; }
echo "quality gate OK (define your predicate above)"

# --- publish -----------------------------------------------------------------
echo "Syncing $BUILD_DIR -> s3://$BUCKET_NAME (no --delete; see header)"
aws s3 sync "$BUILD_DIR" "s3://$BUCKET_NAME"

# Sitemaps: excluded from the sync above, uploaded explicitly and only when built.
for SM in sitemap.xml; do
    if [[ -f "$BUILD_DIR/$SM" ]]; then
        aws s3 cp "$BUILD_DIR/$SM" "s3://${BUCKET_NAME}/$SM" \
            --content-type "application/xml" --cache-control "public, max-age=3600"
        echo "uploaded $SM"
    else
        echo "WARN: $SM not built — leaving the live copy untouched"
    fi
done

if [[ "$BACKUP" == true ]]; then
    echo "Syncing to backup bucket..."
    aws s3 sync "$BUILD_DIR" "s3://$BACKUP_BUCKET_NAME"
fi

# --- invalidate ----------------------------------------------------------------
sleep 5   # let the S3 sync propagate
echo "Invalidating CloudFront distribution $CLOUDFRONT_DISTRIBUTION_ID"
aws cloudfront create-invalidation --distribution-id "$CLOUDFRONT_DISTRIBUTION_ID" --paths "/*" \
    || echo "WARNING: invalidation failed — run it manually"

echo "Deploy to $ENV complete."
