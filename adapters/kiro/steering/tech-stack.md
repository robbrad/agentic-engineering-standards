---
inclusion: always
---

# Tech Stack and Tooling

These are defaults for new projects. In an existing project, use what it already uses.

## Stack
- Backend and Lambda code: Python 3.12 or later (`python3.13` or `python3.14` for new Lambda functions).
- Frontend and CDK: TypeScript with `strict: true` on Node.js 22 or 24 LTS (`nodejs22.x` or `nodejs24.x` for Lambda; `nodejs20.x` was deprecated in April 2026).
- Infrastructure: AWS CDK v2 in TypeScript.
- Frontend: Next.js static export served from S3 through CloudFront.
- Validation and settings: Pydantic v2 in Python, zod in TypeScript.
- Lambda utilities: Powertools for AWS Lambda (logging, tracing, metrics, idempotency, batch processing, event handlers).
- Testing: pytest with pytest-mock, moto, and Hypothesis; vitest with aws-sdk-client-mock and fast-check; Playwright for browser tests.
- Linting and formatting: ruff for Python; eslint and prettier for TypeScript. Pre-commit hooks and CI enforce them.

## Python environment
- Each project has its own virtual environment at `.venv/` in the project root.
- Run tools through it: `.venv/bin/python`, `.venv/bin/pytest`, or `uv run <tool>`. Don't `source` the activate script, because each command runs in a fresh shell.
- Prefer `uv` for creating environments and installing dependencies (`uv venv`, then `uv pip install -r requirements.txt`, or `uv sync` with a `pyproject.toml`).

## Terminal
- Write multi-line scripts, such as inline Python, heredocs, and long pipelines, to a file and run the file. Long multi-line inline commands can be fragile in agent terminals, and a file is easier to review and rerun.
- Use one-shot test commands (`pytest`, `vitest --run`), never watch mode. Don't start dev servers or other long-running processes yourself; give the user the command to run.
- Keep repeatable operations (deploy, destroy, diff, seeding data) as scripts in `scripts/` so anyone can rerun them from a clean checkout.
- Run installs, builds, local tests, `cdk synth`, and `cdk diff` yourself. For `cdk deploy`, `cdk destroy`, and any other command that creates, changes, or deletes AWS resources, prepare the script and get the confirmation that `agent-safety.md` describes.
- Pass `--profile` and `--region` explicitly on every AWS CLI and CDK command. Scripts take the profile and region as arguments instead of hard-coding them.
