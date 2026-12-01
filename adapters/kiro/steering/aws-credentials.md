---
inclusion: always
---

# AWS Credentials Management

## Core rules
- Pass `--profile` and `--region` explicitly on every AWS CLI and CDK command so ambient configuration never decides where a command lands.
- The user handles authentication through their approved mechanism, such as IAM Identity Center. Agents never automate interactive login or credential refresh.
- Never place access keys, session tokens, or generated credential exports in source files, scripts, logs, or shell history.
- Never read or print credential material: credential files, token caches, environment dumps, or output from credential-export commands.
- Account configuration belongs in the project's `aws-config.md` instruction file.

## Account and Region selection
1. Use an account, Region, or profile explicitly specified in the task or project instructions.
2. Otherwise use the purpose-specific target recorded by the project, such as production or disaster recovery.
3. Otherwise use the primary configuration from `aws-config.md`.
4. Ask the user when the target remains ambiguous.

## Missing configuration
If the project has no `aws-config.md`, or the file still contains placeholders, the target is undeclared. Ask the user for the account alias and ID, primary Region, named profile, and project tier before running AWS commands.

## Confirm the target before changing resources
Before a command that creates, changes, or deletes resources, run `aws sts get-caller-identity --profile <profile> --region <region>` and compare the account with the one recorded for the target. If they differ, or no account is recorded, stop and ask. An expired session fails loudly; a valid session for the wrong account succeeds quietly.

## Authentication and authorization failures
1. Apart from the target check above, run the requested AWS operation rather than checking credentials preemptively.
2. If it fails for authentication, verify with `aws sts get-caller-identity --region <region> --profile <profile>`.
3. Tell the user that AWS authentication failed and ask them to authenticate through their normal process.
4. Stop. Do not attempt to create credentials, refresh sessions, or weaken authentication.
5. An access-denied error is not an authentication failure. Report the denied action and resource, and stop. Do not switch profile, assume another role, or widen a policy to get past it because the denial may be the control working.
