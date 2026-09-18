# Database access & backup patterns

Private RDS access without opening ports: SSM Session Manager tunnels,
credentials from SSM Parameter Store, `pg_dump` backups. Nothing sensitive
lives in any script — set `KITA_PREFIX` (default `APP`) to namespace the
SSM paths and stack names.

## Files

| File | What it is |
|---|---|
| `ssm-db-tunnel.sh` | Self-healing SSM port-forward to RDS. Usage: `./ssm-db-tunnel.sh [dev\|prod]` |
| `pg-backup-via-tunnel.sh` | `pg_dump` (custom format) over the tunnel. Timestamped files in `./backups/` |
| `postgres-mcp-from-ssm.sh` | Registers a Postgres MCP server from SSM-stored config |

## Spin up standalone

Prerequisites: a bastion instance with the SSM agent (see
`../cloudformation/bastion.yaml` — it self-registers
`/<prefix>/bastion/<env>/instance-id`), DB credentials in SSM Parameter
Store as SecureStrings under `/<prefix>/DATABASE/` (`DBA_USER`,
`DBA_PASSWORD`, or a JSON blob at `CONFIG/DEV`), and a CloudFormation stack
named `<prefix>DB-<env>` whose outputs include `RDSEndpoint`.

```bash
export KITA_PREFIX=myapp AWS_REGION=us-east-1

# 1. Open the tunnel (dev -> localhost:8889, prod -> localhost:8890).
#    Self-heals: re-establishes the session if the port check fails.
./ssm-db-tunnel.sh dev &

# 2. Back up through the tunnel (timestamped, custom format).
./pg-backup-via-tunnel.sh

# 3. (optional) point a Postgres MCP server at it for agent access.
./postgres-mcp-from-ssm.sh
```

## Design notes

- **Bastion discovery order**: `/<prefix>/bastion/<env>/instance-id` →
  `/<prefix>/pgbouncer/<env>/instance-id` → `/<prefix>/bastion/prod/instance-id`.
  The jump host is a VPC-level resource, not environment-level — the prod
  bastion reaches the dev RDS because both sit in the same VPC.
- **RDS endpoint resolved from the stack output**, never hardcoded — dev
  databases are rebuilt from prod snapshots, and each restore produces a new
  auto-generated instance name.
- **Per-environment local ports** so dev and prod tunnels run side by side.
- `pg_dump --format=custom` for reliability; backups land in `./backups/` with
  timestamps.
