#!/bin/bash
KITA_PREFIX="${KITA_PREFIX:-APP}"
# Wire a Postgres MCP server from SSM-stored config.
# Fetches {user,password,host,port,database} from an SSM parameter, builds
# the connection string, and registers the @modelcontextprotocol/server-postgres
# MCP server with the Claude CLI. Re-run to rotate the registration.
# Postgres MCP Server wrapper - fetches DB config from AWS SSM and starts the MCP server

claude mcp remove postgres-db  # change to your server name 
DB_CONFIG=$(aws ssm get-parameter --name '/${KITA_PREFIX}/DATABASE/CONFIG/DEV' --with-decryption --query 'Parameter.Value' --output text)
CONNECTION_STRING=$(echo $DB_CONFIG | jq -r '"postgresql://\(.user):\(.password)@\(.host):\(.port)/\(.database)?sslmode=no-verify"')
claude mcp add postgres-db -- npx -y @modelcontextprotocol/server-postgres "$CONNECTION_STRING"  # change postgres-db to your server name
