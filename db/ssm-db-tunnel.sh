# SSM port-forward tunnel to RDS, self-healing. Bastion discovery order:
#   1. SSM param /${KITA_PREFIX}/bastion/<env>/instance-id

# Configuration — override via environment.
AWS_REGION="${AWS_REGION:-us-east-1}"
KITA_PREFIX="${KITA_PREFIX:-APP}"
#   2. SSM param /${KITA_PREFIX}/pgbouncer/<env>/instance-id
#   3. SSM param /${KITA_PREFIX}/bastion/prod/instance-id (VPC-level jump host)
# The RDS endpoint is resolved from the CloudFormation stack output
# (RDSEndpoint) rather than hardcoded — dev restores produce new instance
# names. Local port per env so dev and prod tunnels run side by side.
#!/bin/bash

# Configuration
ENVIRONMENT=${1:-dev}                                 # Environment (default: dev)

# Try bastion first, fall back to pgbouncer instance
INSTANCE_ID=$(aws ssm get-parameter --name "/${KITA_PREFIX}/bastion/$ENVIRONMENT/instance-id" --query 'Parameter.Value' --output text --region $AWS_REGION 2>/dev/null)

if [ $? -ne 0 ] || [ "$INSTANCE_ID" == "None" ] || [ -z "$INSTANCE_ID" ]; then
    echo "Bastion not found, falling back to PgBouncer instance..."
    INSTANCE_ID=$(aws ssm get-parameter --name "/${KITA_PREFIX}/pgbouncer/$ENVIRONMENT/instance-id" --query 'Parameter.Value' --output text --region $AWS_REGION 2>/dev/null)
fi

# Last resort: the jump host is a VPC-level resource, not an environment-level
# one. Dev has no bastion of its own, and the prod bastion reaches the dev RDS
# because both sit in the same VPC. Only the tunnel hops through it; the
# database it forwards to is still chosen by $ENVIRONMENT below.
if [ $? -ne 0 ] || [ "$INSTANCE_ID" == "None" ] || [ -z "$INSTANCE_ID" ]; then
    echo "No $ENVIRONMENT jump host, using the prod bastion to reach the VPC..."
    INSTANCE_ID=$(aws ssm get-parameter --name "/${KITA_PREFIX}/bastion/prod/instance-id" --query 'Parameter.Value' --output text --region $AWS_REGION 2>/dev/null)
fi

# Local port per environment, so a dev and a prod tunnel can run side by side.
if [ "$ENVIRONMENT" == "prod" ]; then
    LOCAL_PORT=8890
else
    LOCAL_PORT=8889
fi

# Resolve the RDS endpoint from the stack rather than hardcoding it. Dev is
# rebuilt by restoring a prod snapshot, and each restore produces a new
# auto-generated instance name — a hardcoded host is wrong the moment dev is
# re-seeded. The stack output always names the current instance.
RDS_HOST=$(aws cloudformation describe-stacks \
    --stack-name "${KITA_PREFIX}DB-$ENVIRONMENT" \
    --query "Stacks[0].Outputs[?OutputKey=='RDSEndpoint'].OutputValue" \
    --output text --region $AWS_REGION 2>/dev/null)

if [ -z "$RDS_HOST" ] || [ "$RDS_HOST" == "None" ]; then
    echo "Error: could not read the RDS endpoint from stack ${KITA_PREFIX}DB-$ENVIRONMENT."
    exit 1
fi

echo "Forwarding localhost:$LOCAL_PORT -> $RDS_HOST:5432 ($ENVIRONMENT)"
REMOTE_PORT=5432                                # RDS port
LOG_FILE="./ssm_tunnel.log"              # Log file path (renamed for clarity)

# Validate instance ID retrieval
if [ $? -ne 0 ] || [ "$INSTANCE_ID" == "None" ] || [ -z "$INSTANCE_ID" ]; then
    echo "Error: Could not retrieve instance ID from SSM parameters."
    echo "Tried: '/${KITA_PREFIX}/bastion/$ENVIRONMENT/instance-id' and '/${KITA_PREFIX}/pgbouncer/$ENVIRONMENT/instance-id'"
    echo "Deploy the bastion stack: cd aws && ./deploy.sh $ENVIRONMENT bastion"
    exit 1
fi

echo "Using instance: $INSTANCE_ID for environment: $ENVIRONMENT"

rm -f $LOG_FILE # Remove the log file if it exists

# Function to check if the tunnel is active
check_tunnel() {
    nc -z localhost $LOCAL_PORT 2>/dev/null
    return $?
}

# Function to start the SSM port forwarding session
start_tunnel() {
    echo "$(date) - Starting SSM port forwarding session..." >> $LOG_FILE
    aws ssm start-session \
        --target $INSTANCE_ID \
        --document-name AWS-StartPortForwardingSessionToRemoteHost \
        --parameters host="$RDS_HOST",portNumber="$REMOTE_PORT",localPortNumber="$LOCAL_PORT" >> $LOG_FILE 2>&1 &
    TUNNEL_PID=$!
    echo "$(date) - SSM session start attempted with PID $TUNNEL_PID" >> $LOG_FILE
}

# Main loop
while true; do
    if ! check_tunnel; then
        echo "$(date) - Tunnel check failed." >> $LOG_FILE # Log check failure
        echo "$(date) - Tunnel is down. Restarting SSM session..." >> $LOG_FILE
        if [ ! -z "$TUNNEL_PID" ]; then # Check if PID exists
             echo "$(date) - Attempting to kill existing tunnel process (PID $TUNNEL_PID)..." >> $LOG_FILE # Log kill attempt
             kill -9 $TUNNEL_PID >> $LOG_FILE 2>&1 # Capture kill output
        fi
        start_tunnel
    else
        echo "$(date) - Tunnel is active." >> $LOG_FILE
    fi
    sleep 5  # Check every 5 seconds
done
