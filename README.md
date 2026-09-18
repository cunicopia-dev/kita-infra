# kita-infra

AWS infrastructure & platform patterns for the **kita** fleet (Keith's
Information Technology Architecture) — the reusable half of a micro-SaaS
foundation: networking, bastion access, container registry, deploys,
database access/backup, batch cron, and an agent-dispatch pattern.

Everything here is generic framework. No product names, no domain logic, no
credentials. Bring your own prefix and deploy.

> **Caveat:** the CloudFormation templates have **not** been
> `validate-template`d (no AWS credentials were in scope when they were
> generalized). Validate on first deploy:
> `aws cloudformation validate-template --template-body file://cloudformation/vpc.yaml`

## Layout

| Directory | Contents |
|---|---|
| `cloudformation/` | `vpc.yaml` — 3-tier VPC (public/private/DMZ, 3 AZs); `bastion.yaml` — disposable SSM bastion; `ecr-repo.yaml` — ECR repository |
| `lambda-docker/` | One Dockerfile that packages N Lambda functions via `FUNCTION_DIR` build arg |
| `deploy/` | `phased-stack-deploy.sh` — phased CFN/SAM orchestrator; `push-to-ecr.sh`; `static-site-deploy.sh` — S3+CloudFront with quality gate |
| `db/` | Self-healing SSM tunnel to RDS, `pg_dump` backup via tunnel, Postgres MCP wiring from SSM |
| `cron/` | Batch-job cron skeleton: one library file, one function per job, one log per job |
| `cron-dispatch/` | GitHub-issues-as-work-queue agent dispatcher (`dispatch.sh` + automation library) |

Each directory has its own README with spin-up instructions.

## Quickstart

```bash
# 0. Pick your prefix (default APP) and region
export KITA_PREFIX=myapp AWS_REGION=us-east-1

# 1. Networking: 3-tier VPC
aws cloudformation deploy \
  --stack-name $KITA_PREFIX-vpc \
  --template-file cloudformation/vpc.yaml \
  --parameter-overrides ProjectPrefix=$KITA_PREFIX \
  --capabilities CAPABILITY_NAMED_IAM

# 2. Bastion (pass the VPC stack's outputs)
VPC_ID=$(aws cloudformation describe-stacks --stack-name $KITA_PREFIX-vpc \
  --query "Stacks[0].Outputs[?OutputKey=='VPCId'].OutputValue" --output text)
SUBNET_ID=$(aws cloudformation describe-stacks --stack-name $KITA_PREFIX-vpc \
  --query "Stacks[0].Outputs[?OutputKey=='PrivateSubnet1Id'].OutputValue" --output text)
aws cloudformation deploy \
  --stack-name $KITA_PREFIX-bastion-prod \
  --template-file cloudformation/bastion.yaml \
  --parameter-overrides ProjectPrefix=$KITA_PREFIX Environment=prod \
      VpcId=$VPC_ID PrivateSubnetId=$SUBNET_ID \
  --capabilities CAPABILITY_NAMED_IAM

# 3. Container registry (deploy BEFORE the workload stack)
aws cloudformation deploy \
  --stack-name $KITA_PREFIX-ecr-myapp \
  --template-file cloudformation/ecr-repo.yaml \
  --parameter-overrides ProjectPrefix=$KITA_PREFIX ProjectName=myapp Environment=dev

# 4. DB tunnel + backup (needs the bastion from step 2)
./db/ssm-db-tunnel.sh prod &
./db/pg-backup-via-tunnel.sh
```

## Parameters

**Shell scripts** — environment variables, all optional:

| Variable | Default | Used by |
|---|---|---|
| `KITA_PREFIX` | `APP` | all `db/` scripts — namespaces SSM paths (`/<prefix>/...`) and stack names |
| `AWS_REGION` | `us-east-1` | all scripts |
| `DB_NAME` | `${KITA_PREFIX}DB` | `pg-backup-via-tunnel.sh` |
| `LOCAL_TUNNEL_PORT` | `8889` | `pg-backup-via-tunnel.sh` (tunnel itself uses 8889 dev / 8890 prod) |

**`cloudformation/vpc.yaml`** — `ProjectPrefix` (default `APP`), `VpcCidr`
(default `10.0.0.0/16`), plus one CIDR parameter per subnet
(`PrivateSubnet1Cidr` … `DMZSubnet2Cidr`) with RFC1918 example defaults.
Every subnet CIDR must sit inside `VpcCidr`. The DMZ SSH rule resolves the
office IP from SSM at deploy time:
`/​<ProjectPrefix>​/networking/office-ip` — create that parameter first.

**`cloudformation/bastion.yaml`** — `ProjectPrefix`, `Environment`
(dev/prod), `VpcId`, `PrivateSubnetId`. The instance self-registers
`/<prefix>/bastion/<env>/instance-id` in SSM so `db/ssm-db-tunnel.sh` can
find it. No inbound ports — SSM Session Manager only.

**`cloudformation/ecr-repo.yaml`** — `ProjectPrefix`, `ProjectName`,
`Environment`. Deploy first, push an image, then deploy the workload.

**`deploy/` scripts** — `phased-stack-deploy.sh` takes `<dev|prod>
[category]`; fill the `*_STACKS` arrays with your template names.
`static-site-deploy.sh` takes `<dev|prod>`; set your bucket names and the
14-char CloudFront distribution ID. `push-to-ecr.sh` takes the repo name
from `REPO_NAME`.

## Conventions

- `KITA_PREFIX` / `ProjectPrefix` namespace everything: SSM paths, stack
  names, resource tags, ECR repos. Default `APP` keeps old scripts working.
- Secrets never live in this repo. DB credentials are SSM SecureStrings
  referenced by path; shapes are documented, values are not.
- `cron-dispatch/` is the agent work-queue pattern (verbatim mechanics):
  swap the worker backend in `dispatch_issue` for your own agent runner.

## Part of the kita fleet

`kita-infra` is one repo in the kita micro-SaaS framework. It pairs with
the other kita repos (web, api, auth, db patterns, …) — infra first,
everything else on top.
