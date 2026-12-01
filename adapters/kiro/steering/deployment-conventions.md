---
inclusion: fileMatch
fileMatchPattern:
  - "infra/**"
  - "**/cdk.json"
  - "**/bin/*.ts"
  - "**/lib/**/*-stack.ts"
  - "scripts/{deploy,destroy,diff}*"
  - "**/Dockerfile*"
  - "**/docker-compose*"
  - "**/buildspec*"
---

# Deployment Conventions

Demos and prototypes deploy fast, but never sloppily. Every deployment is reproducible from a clean checkout, with no hand-built environments.

## Environments

| Environment | Purpose | Lifecycle |
|---|---|---|
| Local | Development and unit tests | Developer machine |
| Dev | Integration tests and shared demos | Long-running; one stack per developer or branch when tests need isolation |
| Demo | Stakeholder presentations | Deployed on demand, torn down afterwards |
| Prod | Production-tier projects only | Long-lived, in its own account, changed through a pipeline; a direct agent change requires a named exception under `agent-safety.md` |

## Infrastructure
- All infrastructure is AWS CDK v2 in TypeScript, with no console changes and no hand-written CloudFormation. Secret values are the exception: the user or service sets them directly in the secret store, outside the template (`security-wellarchitected.md`).
- Split stacks when resources have different lifecycles: for example, a stateful stack for tables, buckets, and databases, and a stateless stack for Lambda, API Gateway, and CloudFront. This reduces the blast radius but does not remove replacement or data-loss risk. In production, turn on termination protection for the stateful stack.
- Otherwise keep resources together in one stack until they need a different lifecycle.
- Removal policies and deletion protection follow the project tier (project-tiers.md).
- Tag every resource with `Project`, `Environment`, and `Owner` by applying `Tags.of(app).add(...)` in the app entry point.
- Apply cdk-nag to the whole app: `Aspects.of(app).add(new AwsSolutionsChecks())`.

## CDK practices
These follow the AWS CDK best-practices guide.
- Model each logical unit (an API, a website, a pipeline of functions) as a construct, and use stacks only to compose and deploy constructs.
- Constructs and stacks take their configuration through props. Read environment variables and context only in `bin/app.ts`.
- Treat a change to the construct ID or tree position of a stateful resource as a replacement risk. Review the synthesized logical ID and `cdk diff`, then plan retention, backup, or migration before deployment. A unit test that asserts stable logical IDs can guard against accidental renames.
- Let CDK generate physical names; don't set `bucketName`, `tableName`, or `functionName`. Pass generated names to code through environment variables or construct references.
- Give each Lambda function an explicit log group with a retention period (the function's `logGroup` prop), because CDK keeps logs forever by default.
- Bundle each function's dependencies with it: `NodejsFunction` (esbuild) for TypeScript, a bundled asset for Python. Use layers only for large shared binaries or the Powertools layer.
- Set Lambda memory and timeout from measurements (AWS Lambda Power Tuning, Powertools metrics), not guesses.
- Make decisions in code at synth time, with `if` statements and loops, rather than CloudFormation `Parameters` and `Conditions`.
- Keep synth free of side effects and network calls. Use `fromLookup` context providers for environment facts, and commit `cdk.context.json` so every synth produces the same template.
- Grant permissions with the constructs' `grant*` methods instead of writing IAM policies by hand.
- Model every stage (dev, demo, prod) in code, with its own stack instances and configuration values.

## Layout

```text
infra/
├── bin/app.ts                # CDK app entry point
├── lib/stateful-stack.ts     # tables, buckets, databases
├── lib/stateless-stack.ts    # Lambda, API Gateway, CloudFront
├── cdk.json
└── package.json
scripts/
├── deploy-infra.sh           # CDK deploy, without frontend content
├── verify-access-gates.sh    # anonymous API and private-origin denial
├── deploy-frontend.sh        # full build, S3 sync, CloudFront invalidation
├── smoke.sh                  # deployed public and authenticated journeys
├── diff.sh                   # cdk diff
└── destroy.sh                # tier-aware teardown
```

Every script takes the AWS profile and Region as arguments (for example `scripts/deploy-infra.sh <profile> <region>`) and makes both values explicit in the AWS CLI or CDK command it runs.

## Frontend hosting
- Build the Next.js site as a static export: set `output: 'export'` in `next.config.js`, and `next build` writes the site to `out/`. The old `next export` command was removed in Next.js 14.
- Host it in a private bucket behind CloudFront with origin access control:

```typescript
const siteBucket = new s3.Bucket(this, 'SiteBucket', {
  blockPublicAccess: s3.BlockPublicAccess.BLOCK_ALL,
  enforceSSL: true,
  removalPolicy: RemovalPolicy.DESTROY, // demo tier; see project-tiers.md
  autoDeleteObjects: true,
})

new cloudfront.Distribution(this, 'SiteDistribution', {
  defaultBehavior: {
    origin: origins.S3BucketOrigin.withOriginAccessControl(siteBucket),
    viewerProtocolPolicy: cloudfront.ViewerProtocolPolicy.REDIRECT_TO_HTTPS,
  },
  defaultRootObject: 'index.html',
})
```

- After `verify-access-gates.sh` passes, deploy the full frontend with `aws s3 sync out/ s3://<bucket> --delete`, then invalidate CloudFront with the path `/*`, which counts as a single invalidation path. Frontend-only redeployments rerun the access gate before the sync; they do not need a CDK deploy.

## Deploying
- Run `cdk diff` before every deploy and review it for security changes, resource replacements, and cost.
- Deploy and destroy only through the scripts in `scripts/`. The user runs them, or confirms you running them (`agent-safety.md`).
- Treat authentication and origin access as release gates, not post-deployment checks, because discovering open access after upload means the content was already exposed. Use this order and stop when any step cannot prove its expected result:
  1. `deploy-infra.sh` creates the restricted API, empty origin, and CloudFront distribution.
  2. `verify-access-gates.sh` requires an identifiable anonymous 401 or 403 from every restricted API path.
  3. The same script uploads one harmless probe object, requires direct S3 access to that known key to fail, and requires CloudFront access to succeed.
  4. Only after those checks pass, `deploy-frontend.sh` uploads the full frontend and invalidates CloudFront.
  5. `smoke.sh` proves the deliberately public paths work anonymously and restricted user journeys require authentication. List every deliberately public route in the README.

## Teardown
- Every project has a tier-aware `scripts/destroy.sh`. It removes disposable resources and preserves resources that the project's retention policy protects. Demo-tier buckets may set `autoDeleteObjects: true` so their stacks delete cleanly.
- After a teardown, check for retained resources such as log groups, buckets, tables, and snapshots, and list them for the user.
