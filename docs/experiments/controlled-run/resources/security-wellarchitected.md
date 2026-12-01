---
inclusion: always
---

# Security and AWS Well-Architected

Security is part of every design decision. The baseline below applies at every tier, demos included; project-tiers.md says what production adds.

## Baseline for every tier
- Authentication uses Amazon Cognito, IAM, or IAM Identity Center. Never build credential storage, password handling, or token issuance. Every API Gateway route has an authorizer unless it is deliberately public, and public routes are listed in the README. A Lambda authorizer verifies tokens from an approved issuer with a maintained library; it does not invent a new authentication scheme.
- Authentication proves who the caller is; it does not prove that they may act on a specific resource. Authorize each resource operation against the identity from the authorizer context, never an identity supplied in the path, query, or body. Prove it with a test in which one caller requests another caller's resource and is refused. Return 404 when the caller should not learn that the resource exists.
- IAM follows least privilege: grant access with CDK `grant*` methods, scope policies to specific resource ARNs, and avoid `*` actions. Services talk to each other through IAM roles; access keys never appear in code or configuration.
- Secrets live in Secrets Manager or SSM Parameter Store (`SecureString`), never in code or committed files. A secret value also stays out of CDK props, context, outputs, and function environment variables because anyone who can read the template or function configuration can read it there. The user sets the value in the secret store outside CloudFormation, or the service generates it there. Code receives the secret's name or ARN and reads the value at runtime under a role scoped to that secret.
- Data in transit uses HTTPS with TLS 1.2 or later; no plain HTTP endpoints.
- Data at rest keeps service default encryption on (S3 and DynamoDB encrypt by default). Production may need customer-managed KMS keys (project-tiers.md).
- Every S3 bucket blocks public access. Serve web content through CloudFront with origin access control (`S3BucketOrigin.withOriginAccessControl`), not S3 website hosting, public buckets, or the deprecated `S3Origin` with an origin access identity.
- Security groups open only the ports and sources that are needed. CDK security groups allow all outbound traffic by default, so set `allowAllOutbound: false` and add explicit egress rules wherever outbound access should be limited.
- Treat all input as untrusted. Validate it at the boundary against an allowlist of what's acceptable (type, length, format, range); bound the input length and anchor regular expressions before matching. Validation isn't the defense against injection: use parameterized queries and expression attribute values, and never build SQL, Gremlin, openCypher, or DynamoDB expressions by string concatenation.
- Authorization and validation fail closed: if a check can't complete, deny the request. Error responses never reveal stack traces, internal details, or secrets.
- Run cdk-nag (`AwsSolutionsChecks`) on every app. Fix findings, or suppress them with a written reason.
- Review internet-facing changes against the OWASP Top 10:2025, which is led by broken access control, security misconfiguration, and software supply chain failures.

## Networking
- Put a Lambda function in a VPC only when it must reach VPC resources such as RDS, Neptune, ElastiCache, or private endpoints. VPC placement adds NAT or endpoint costs.
- When compute runs in a VPC, use private subnets, gateway endpoints for S3 and DynamoDB (they're free), and interface endpoints or a NAT gateway for other AWS APIs. NAT gateways and interface endpoints have hourly and data-processing charges, so compare current regional pricing before choosing.
- Public subnets hold only load balancers and NAT gateways.

## Well-Architected pillars
Apply each pillar in proportion to the project tier.
- Operational excellence: everything is defined in CDK and reproducible from a clean checkout; logs are structured.
- Security: the baseline above.
- Reliability: timeouts on every network call, SDK-configured retries, DLQs or on-failure destinations for asynchronous work, and Multi-AZ with backups in production.
- Performance: cache read-heavy paths (CloudFront, API Gateway caching, DAX, or ElastiCache); batch DynamoDB reads and writes instead of calling them in loops; keep timeouts ordered so Lambda's is shorter than API Gateway's, which is shorter than the client's; use RDS Proxy or the Aurora Data API for relational databases from Lambda.
- Cost: on-demand and serverless capacity for demos and prototypes; scale to zero where possible (Lambda, DynamoDB on-demand, Aurora Serverless v2); tag resources for cost allocation; check every `cdk diff` for NAT gateways, large instances, provisioned capacity, and provisioned IOPS.
- Sustainability: managed services over self-hosted ones; right-size memory and capacity.

## Using current AWS guidance
- When choosing services, designing a new architecture, or making a security-relevant decision, check current guidance in the AWS Knowledge MCP server, which covers AWS documentation, What's New posts, blogs, and Well-Architected guidance. If it isn't available, use the AWS documentation and say so.
- Record the project's security-relevant decisions in the README: what's public, how authentication works, and where data is stored.
