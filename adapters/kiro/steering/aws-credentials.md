---
inclusion: always
---

# AWS Credentials Management

## Core rules
- Pass `--profile` and `--region` explicitly on every AWS CLI and CDK command.
- The user handles authentication through their approved mechanism, such as IAM Identity Center. Agents never automate interactive login or credential refresh.
- Never place access keys, session tokens, or generated credential exports in source files, scripts, logs, or shell history.
- Account configuration belongs in the project's `aws-config.md` instruction file.

## Account and Region selection
1. Use an account, Region, or profile explicitly specified in the task or project instructions.
2. Otherwise use the purpose-specific target recorded by the project, such as production or disaster recovery.
3. Otherwise use the primary configuration from `aws-config.md`.
4. Ask the user when the target remains ambiguous.

## Missing configuration
If `aws-config.md` does not exist, ask the user for the account alias, primary Region, named profile, and project tier before running AWS commands.

## Authentication failures
1. Run the requested AWS operation normally rather than checking credentials preemptively.
2. If it fails for authentication, verify with `aws sts get-caller-identity --region <region> --profile <profile>`.
3. Tell the user that AWS authentication failed and ask them to authenticate through their normal process.
4. Stop. Do not attempt to create credentials, refresh sessions, or weaken authentication.
