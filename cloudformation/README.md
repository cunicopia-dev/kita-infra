# CloudFormation patterns

Generic, deployable infrastructure templates extracted from production stacks.

## Files

| File | Source | What it is |
|---|---|---|
| `vpc.yaml` | `aws/prof-vpc.yaml` | 3-tier VPC: `10.0.0.0/16` across 3 AZs — private `/19` x3 (workloads), public `/21` x3 (load balancers), DMZ `/24` x2 (NAT instances). Internet gateway, 3 route tables, all associations, exports for cross-stack wiring (`APP-vpc-VPCID`, `APP-vpc-PrivateSubnet1ID`, …). |
| `bastion.yaml` | `aws/prof-bastion.yaml` | Disposable SSM bastion: `t4g.nano` (ARM) in a private subnet, **no inbound ports** (Session Manager only), ASG min=max=1, self-registers its instance ID to SSM parameter `/APP/bastion/<env>/instance-id` via user-data so the tunnel script can find it. Imports VPC/subnet via `Fn::FindInMap` + `ImportValue` from the VPC stack's exports. |
| `ecr-repo.yaml` | `mcp-server/agentcore/infra/10-ecr.yaml` | ECR repository with scan-on-push, mutable tags, lifecycle rule (keep 10). Deploy this **first**, push an image, then deploy the workload — runtimes validate the image at create time, so a single stack fails on first deploy with an empty repo. |

## Spin up standalone

```bash
# 1. Network foundation
aws cloudformation deploy --template-file vpc.yaml \
  --stack-name APP-vpc --parameter-overrides ProjectName=myapp

# 2. Bastion for DB tunnels (uses the VPC stack's exports)
aws cloudformation deploy --template-file bastion.yaml \
  --stack-name APP-bastion-prod --parameter-overrides Environment=prod \
  --capabilities CAPABILITY_NAMED_IAM

# 3. Container registry (before any workload that references an image)
aws cloudformation deploy --template-file ecr-repo.yaml \
  --stack-name APP-ecr-myservice-dev \
  --parameter-overrides ProjectName=myservice Environment=dev
```

Replace every `APP-` prefix with your project prefix. CIDR blocks are RFC1918
examples — adjust to your address plan. Region is whatever you pass to the CLI.
