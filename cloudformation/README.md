# CloudFormation patterns

Generic, deployable infrastructure templates extracted from production stacks.

## Files

| File | Source | What it is |
|---|---|---|
| `vpc.yaml` | `aws/prof-vpc.yaml` | 3-tier VPC: `10.0.0.0/16` across 3 AZs — private `/19` x3 (workloads), public `/21` x3 (load balancers), DMZ `/24` x2 (NAT instances). Internet gateway, 3 route tables, NACLs, all associations, exports for cross-stack wiring (`<stack>-VPCID`, `<stack>-PrivateSubnet1ID`, …). No NAT and no VPC endpoints: the private tier has no egress until you add one. |
| `bastion.yaml` | `aws/prof-bastion.yaml` | Disposable SSM bastion: `t4g.nano` (ARM) in a private subnet, **no inbound ports** (Session Manager only), ASG min=max=1, IMDSv2 only, self-registers its instance ID to SSM parameter `/<prefix>/bastion/<env>/instance-id` via user-data so the tunnel script can find it. Takes `VpcId` and `PrivateSubnetId` parameters (the VPC stack's outputs). The subnet needs egress to SSM (NAT or VPC endpoints). |
| `ecr-repo.yaml` | `mcp-server/agentcore/infra/10-ecr.yaml` | ECR repository with scan-on-push, mutable tags, lifecycle rule (keep 10). Name parts must be lowercase. Deploy this **first**, push an image, then deploy the workload — runtimes validate the image at create time, so a single stack fails on first deploy with an empty repo. |

## Validate

```bash
../scripts/validate.sh          # cfn-lint, offline
../scripts/validate.sh --aws    # plus aws cloudformation validate-template (read-only)
```

All three templates pass both. See the top-level README for setup.

## Spin up standalone

```bash
# 1. Network foundation
aws cloudformation deploy --template-file vpc.yaml \
  --stack-name myapp-vpc --parameter-overrides ProjectPrefix=myapp

# 2. Bastion for DB tunnels (pass the VPC stack's outputs)
aws cloudformation deploy --template-file bastion.yaml \
  --stack-name myapp-bastion-prod \
  --parameter-overrides ProjectPrefix=myapp Environment=prod \
      VpcId=<VPCId output> PrivateSubnetId=<PrivateSubnet1Id output> \
  --capabilities CAPABILITY_NAMED_IAM

# 3. Container registry (before any workload that references an image)
aws cloudformation deploy --template-file ecr-repo.yaml \
  --stack-name myapp-ecr-myservice-dev \
  --parameter-overrides ProjectPrefix=myapp ProjectName=myservice Environment=dev
```

CIDR blocks are RFC1918 examples — adjust to your address plan. Region is
whatever you pass to the CLI. `vpc.yaml` reads the office IP for the DMZ SSH
rule from SSM `/<ProjectPrefix>/networking/office-ip`; create it first.
