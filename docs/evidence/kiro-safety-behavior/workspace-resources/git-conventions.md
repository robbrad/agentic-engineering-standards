---
inclusion: auto
name: git-conventions
description: "Use before committing, creating a branch, or opening or describing a pull request."
---

# Git Conventions

These apply to projects that use Git with pull requests, including GitHub and GitLab.

## Commits
- Make small, logical commits. Commit when the user asks or when their workflow expects it, for example after each completed spec task.
- Keep structural changes (renames, moves, extractions, formatting) in their own commits, separate from behavior changes, so each is easy to review and revert.
- Changes to `contracts/` go in their own commit, ahead of the code that implements them.
- Don't push, force-push, or rewrite published history unless the user asks.

## Commit messages
Use Conventional Commits: `<type>(<scope>): <description>`.

Types: `feat`, `fix`, `refactor`, `perf`, `test`, `docs`, `build`, `ci`, `chore`, `revert`.

- Keep the subject line to 72 characters or fewer, in the imperative mood ("add", not "added"), with no trailing period.
- The body explains why. The diff already shows what.
- Reference the ticket or issue ID when there is one.
- Mark breaking changes with `!` after the type or scope, plus a `BREAKING CHANGE:` footer.
- Good: `feat(api): add cursor pagination to /users`
- Bad: `updated stuff`, `fix bug`

## Branches
- `main` is production-ready and protected. Changes reach it only through pull requests.
- Name branches `feat/<ticket>-<short-desc>`, `fix/<ticket>-<short-desc>`, or `chore/<desc>`, and create them from `main`.
- Keep branches short-lived: merge to `main` at least daily when the work allows, with only a few branches active at once. Long-lived branches drift and conflict.
- Rebase on `main` before merging, and delete the branch after merging.

## Pull requests
- Each pull request is one self-contained change. Around 100 changed lines is comfortable to review; 1,000 is usually too many, so split it. Put refactorings in their own pull request, separate from features and fixes.
- The title follows the commit convention, for example `feat(auth): add Cognito authorizer`, and works on its own when someone skims the history.
- The description says what problem the change solves, why this approach, how it was tested, and its risks, shortcomings, and rollback plan. "Fix bug" isn't a description.
- New or changed behavior comes with tests.

## Never commit
- Secrets, credentials, or any `.env` or `.env.*` file. Commit a `.env.example` instead.
- Build output and installed dependencies. The default `.gitignore` covers `node_modules/`, `.venv/`, `cdk.out/`, `dist/`, `out/`, `.next/`, `__pycache__/`, `.pytest_cache/`, `.env`, `.env.*` while keeping `.env.example`, `*.log`, and `.DS_Store`.
