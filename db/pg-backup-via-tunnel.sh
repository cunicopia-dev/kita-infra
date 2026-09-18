#!/bin/bash
# pg_dump backup via the SSM tunnel (custom format). Credentials come from
AWS_REGION="${AWS_REGION:-us-east-1}"
KITA_PREFIX="${KITA_PREFIX:-APP}"
# SSM Parameter Store (SecureString); nothing is stored in the script.
# Assumes the tunnel from ssm-db-tunnel.sh is already running.
# Dump remote RDS database via SSM tunnel to local backup file
# Assumes SSM tunnel is already running on localhost:$LOCAL_TUNNEL_PORT (default 8889)
#
# Usage: dump_remote_db.sh [--dos2unix]
#   --dos2unix: Convert line endings to Unix format (for Windows/WSL environments)

set -e

# Parse command line arguments
CONVERT_LINE_ENDINGS=false
while [[ $# -gt 0 ]]; do
    case $1 in
        --dos2unix)
            CONVERT_LINE_ENDINGS=true
            shift
            ;;
        *)
            echo "Unknown option: $1"
            echo "Usage: $0 [--dos2unix]"
            exit 1
            ;;
    esac
done

# Configuration
DB_HOST="localhost"
DB_PORT="${LOCAL_TUNNEL_PORT:-8889}"
DB_NAME="${DB_NAME:-${KITA_PREFIX}DB}"
# Determine project root directory (cross-platform)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../../.." && pwd)"
BACKUP_DIR="$PROJECT_ROOT/backups"
TIMESTAMP=$(date +"%Y-%m-%d_%H-%M-%S")
BACKUP_FILE="$BACKUP_DIR/${KITA_PREFIX}DB_dump_$TIMESTAMP.sql"

# Get database credentials from SSM
echo "Retrieving database credentials from SSM..."
DB_USER=$(aws ssm get-parameter --name "/${KITA_PREFIX}/DATABASE/DBA_USER" --query 'Parameter.Value' --output text --region "$AWS_REGION")
DB_PASSWORD=$(aws ssm get-parameter --name "/${KITA_PREFIX}/DATABASE/DBA_PASSWORD" --with-decryption --query 'Parameter.Value' --output text --region "$AWS_REGION")

# Verify backup directory exists
mkdir -p "$BACKUP_DIR"

# Create database dump (using custom format for reliability)
echo "Dumping database $DB_NAME to $BACKUP_FILE..."
PGPASSWORD="$DB_PASSWORD" pg_dump \
    --host="$DB_HOST" \
    --port="$DB_PORT" \
    --username="$DB_USER" \
    --dbname="$DB_NAME" \
    --no-password \
    --verbose \
    --format=custom \
    --file="$BACKUP_FILE"

echo "Database dump completed successfully!"

# Fix Windows line endings if requested
if [ "$CONVERT_LINE_ENDINGS" = true ]; then
    if command -v dos2unix &> /dev/null; then
        echo "Converting line endings to Unix format..."
        dos2unix "$BACKUP_FILE"
    else
        echo "Warning: dos2unix not found, skipping line ending conversion"
    fi
fi

echo "Backup saved to: $BACKUP_FILE"
echo "File size: $(du -h "$BACKUP_FILE" | cut -f1)"