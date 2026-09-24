# Deploy pipeline patterns

## Files

| File | Source | What it is |
|---|---|---|
| `phased-stack-deploy.sh` | `aws/deploy.sh` (626 lines, ~40 stacks) | Phased CloudFormation/SAM orchestrator. |
| `static-site-deploy.sh` | `scripts/shell/deploy-web-app.sh` | Static site → S3 → CloudFront deploy with quality gate. |
| `push-to-ecr.sh` | `scripts/shell/deploy-to-ecr.sh` | Build + push a Docker image to ECR. `REPO_NAME=myapp-web ./push-to-ecr.sh` (also `ENVIRONMENT`, `AWS_REGION`, `DOCKERFILE`). |

## phased-stack-deploy.sh

Run `../scripts/validate.sh` first; the script's own `validate-template`
pass only catches parse errors, cfn-lint catches the rest.

Declare stack groups in dependency order; the script validates, names, and
deploys them. Fill in the `*_STACKS` arrays with `"name:template:type"` entries
(`type` = `cf` or `sam`):

```bash
./phased-stack-deploy.sh prod infra --dry-run   # validate only, print the plan
./phased-stack-deploy.sh prod infra             # deploy the infra phase
./phased-stack-deploy.sh prod all               # everything, in phase order
```

Conventions baked in (from the production original):

- **Stack naming**: `<prefix>-<name>-<env>`; account-global resources
  (`sns s3 acm vpc waf` — see `GLOBAL_STACKS`) omit the env suffix.
- **Phase order follows `ImportValue` dependencies**: foundation first
  (vpc/sns/s3), then database, then network/pooling, then services, then CDN.
- **Templates > 51,200 bytes** must be staged via `--s3-bucket` — the script
  always passes it (harmless below the limit).
- `--no-fail-on-empty-changeset` so re-runs are idempotent.
- `Environment=<env>` is passed only to templates that declare an
  `Environment` parameter (CloudFormation rejects unknown overrides).
- `CAPABILITY_NAMED_IAM` for stacks that create named IAM resources.

## static-site-deploy.sh

```bash
./static-site-deploy.sh dev              # dev bucket, confirm prompt
./static-site-deploy.sh prod --backup    # prod bucket + backup-bucket sync
```

Three rules that survived real incidents, documented in the header comments:

1. **Never `sync --delete`** when bundle filenames are content-hashed —
   deleting "unreferenced" assets strands pages built against older bundles.
   Accumulation is cheaper than any cleanup.
2. **Quality gate before publish** — define a check for YOUR degraded-build
   failure mode (e.g. pages rendered empty during an API outage) and abort.
3. **Sitemaps excluded from the sync**, uploaded explicitly only when built —
   so no deploy from any branch can delete them.

Config comes from the environment, per target:

| Variable | Needed |
|---|---|
| `SITE_BUCKET_DEV` / `SITE_BUCKET_PROD` | always |
| `CLOUDFRONT_DISTRIBUTION_ID_DEV` / `_PROD` | always (14 chars, e.g. `E1ABCDEFGHIJKL`) |
| `SITE_BACKUP_BUCKET_DEV` / `_PROD` | with `--backup` |
| `BUILD_DIR` | optional, default `./dist` (kita-web's output) |

The script refuses loudly (exit 2) before any AWS call if a value is
missing, malformed, or still a placeholder (`yourapp`, `placeholder`,
`example`). It also refuses when stdin is closed: the confirm prompt is a
human gate, so it does not run unattended.
