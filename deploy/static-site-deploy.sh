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
#      so they always carry the right content type and cache header, and a
#      build that did not produce them leaves the live copies alone.
#
# Usage: ./static-site-deploy.sh <dev|prod> [--backup]
#
# Config comes from the environment, per target. The script refuses to run
# (exit 2, before any AWS call) if a value is missing or still a placeholder:
#   SITE_BUCKET_DEV / SITE_BUCKET_PROD                 S3 bucket for the site
#   CLOUDFRONT_DISTRIBUTION_ID_DEV / ..._PROD          14-char ID, e.g. E1ABCDEFGHIJKL
#   SITE_BACKUP_BUCKET_DEV / ..._PROD                  only with --backup
#   BUILD_DIR                                          default ./dist (kita-web output)
# =============================================================================
set -euo pipefail

usage() { echo "usage: $0 <dev|prod> [--backup]" >&2; exit 2; }
die()   { echo "REFUSING TO DEPLOY: $*" >&2; exit 2; }

ENV="${1:-}"
[[ "$ENV" == dev || "$ENV" == prod ]] || usage
case "${2:-}" in
    "")       BACKUP=false ;;
    --backup) BACKUP=true ;;
    *)        usage ;;
esac

# --- per-environment config (from env; never hardcode real IDs here) -----------
SUFFIX="$(echo "$ENV" | tr '[:lower:]' '[:upper:]')"
bucket_var="SITE_BUCKET_${SUFFIX}"
backup_var="SITE_BACKUP_BUCKET_${SUFFIX}"
dist_var="CLOUDFRONT_DISTRIBUTION_ID_${SUFFIX}"
BUCKET_NAME="${!bucket_var:-}"
BACKUP_BUCKET_NAME="${!backup_var:-}"
CLOUDFRONT_DISTRIBUTION_ID="${!dist_var:-}"
BUILD_DIR="${BUILD_DIR:-./dist}"

# S3 bucket names: 3-63 chars, lowercase letters, digits, dots and hyphens.
check_bucket() {  # <var-name> <value>
    [[ -n "$2" ]] || die "$1 is not set"
    [[ "$2" =~ ^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$ ]] \
        || die "$1='$2' is not a valid S3 bucket name"
    [[ ! "$2" =~ (yourapp|placeholder|example) ]] \
        || die "$1='$2' is still a placeholder"
}
check_bucket "$bucket_var" "$BUCKET_NAME"
[[ "$BACKUP" == true ]] && check_bucket "$backup_var" "$BACKUP_BUCKET_NAME"
[[ -n "$CLOUDFRONT_DISTRIBUTION_ID" ]] || die "$dist_var is not set"
[[ "$CLOUDFRONT_DISTRIBUTION_ID" =~ ^E[A-Z0-9]{13}$ ]] \
    || die "$dist_var='$CLOUDFRONT_DISTRIBUTION_ID' is not a 14-char CloudFront distribution ID"
command -v aws >/dev/null 2>&1 || die "aws CLI not found on PATH"

echo "Target:       $ENV"
echo "Bucket:       s3://$BUCKET_NAME"
[[ "$BACKUP" == true ]] && echo "Backup:       s3://$BACKUP_BUCKET_NAME"
echo "Distribution: $CLOUDFRONT_DISTRIBUTION_ID"
echo "Build dir:    $BUILD_DIR"
if [[ "$ENV" == "prod" ]]; then
    read -r -p "Press enter to continue - WARNING: this publishes to production " \
        || die "no confirmation (stdin closed); this script needs a human at the prompt"
else
    read -r -p "Press enter to continue " \
        || die "no confirmation (stdin closed); this script needs a human at the prompt"
fi

# --- build -------------------------------------------------------------------
# Replace with your framework's static build. Keep data-driven prerenders OUT
# of the app deploy (a separate batch job owns them) if regenerating them is
# slow or hammers your API.
echo "Building..."
# npm run generate   # or: npx next export / hugo / mkdocs build ...
[[ -d "$BUILD_DIR" ]] || die "build produced no $BUILD_DIR (set BUILD_DIR if your output lives elsewhere)"

# --- quality gate ------------------------------------------------------------
# Example: refuse to publish if key pages render empty. Adapt the predicate.
# A real incident: pages generated with empty profiles during an API outage
# shipped over a good site. The gate below is YOUR version of that check.
echo "Quality gate..."
# EMPTY_PAGES=$(grep -rl "PLACEHOLDER_EMPTY_MARKER" "$BUILD_DIR" | wc -l)
# [[ "$EMPTY_PAGES" -gt 0 ]] && { echo "ERROR: $EMPTY_PAGES degraded pages; aborting"; exit 1; }
echo "quality gate OK (define your predicate above)"

# --- publish -----------------------------------------------------------------
SITEMAPS=(sitemap.xml)
SYNC_EXCLUDES=()
for SM in "${SITEMAPS[@]}"; do SYNC_EXCLUDES+=(--exclude "$SM"); done

echo "Syncing $BUILD_DIR -> s3://$BUCKET_NAME (no --delete; see header)"
aws s3 sync "$BUILD_DIR" "s3://$BUCKET_NAME" "${SYNC_EXCLUDES[@]}"

# Sitemaps: excluded from the sync above, uploaded explicitly and only when built.
for SM in "${SITEMAPS[@]}"; do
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
    aws s3 sync "$BUILD_DIR" "s3://$BACKUP_BUCKET_NAME"   # full copy, sitemaps included
fi

# --- invalidate ----------------------------------------------------------------
sleep 5   # let the S3 sync propagate
echo "Invalidating CloudFront distribution $CLOUDFRONT_DISTRIBUTION_ID"
aws cloudfront create-invalidation --distribution-id "$CLOUDFRONT_DISTRIBUTION_ID" --paths "/*" \
    || echo "WARNING: invalidation failed — run it manually"

echo "Deploy to $ENV complete."
