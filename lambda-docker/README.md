# Lambda container-image pattern

One Dockerfile packages N Lambda functions. 20+ production services used this
exact file — the only thing that changed per service was the build arg.

## The pattern

```
backend/lambda/
  <function-name>/lambda_function.py      # handler: lambda_function.lambda_handler
  <function-name>/requirements.txt        # per-function deps (optional)
  common/                                 # shared utilities, copied into every image
```

```bash
# Build the image for function "billing"
docker build --build-arg FUNCTION_DIR=billing \
  -f Dockerfile.lambda-template -t myapp-billing:latest backend/lambda/

# Push and point the Lambda at it
aws ecr get-login-password --region $AWS_REGION | \
  docker login --username AWS --password-stdin $ACCT.dkr.ecr.$AWS_REGION.amazonaws.com
docker tag myapp-billing:latest $ACCT.dkr.ecr.$AWS_REGION.amazonaws.com/myapp-billing-dev:latest
docker push $ACCT.dkr.ecr.$AWS_REGION.amazonaws.com/myapp-billing-dev:latest
aws lambda update-function-code --function-name myapp-billing-dev \
  --image-uri $ACCT.dkr.ecr.$AWS_REGION.amazonaws.com/myapp-billing-dev:latest
```

See `../deploy/push-to-ecr.sh` for the scripted version.

## Why this shape

- **Base image** `public.ecr.aws/lambda/python:3.14` — the official AWS Lambda
  Python image; no custom runtime needed.
- **`ARG FUNCTION_DIR`** selects the function at build time; `common/` is
  always included so shared code never drifts between services.
- **Conditional `pip install`** — functions without a `requirements.txt`
  skip dependency installation; the image stays lean.
- One ECR repo per function per environment (`myapp-billing-dev`),
  created by `../cloudformation/ecr-repo.yaml`.
