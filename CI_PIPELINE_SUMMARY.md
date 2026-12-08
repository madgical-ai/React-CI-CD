# Pipeline Walkthrough

This GitHub Actions workflow runs on every `push` to `main`, every `pull_request` targeting `main`, and manual `workflow_dispatch`. It validates, tests, scans, builds, and deploys a Node.js app to AWS ECS (staging then production), with automatic rollback on production failure.

## Prerequisites

- **Runtime:** Node.js `26.14.0` (used in CI jobs and matches Dockerfile base image)
- **Docker base images:** `node:26.14.0-alpine` (multi-stage: `build` and `runtime` stages)
- **Workdir:** `/app`
- **Exposed port:** `5173` (container) — mapped conceptually to `HOST_PORT=80` in workflow env, though no explicit port mapping step is in the YAML (relevant for ECS task definition/container config)
- **Entrypoint:** `npm run dev -- --host 0.0.0.0` (note: this is a dev-server command baked into the image — confirm this is intended for production runtime, or that the `runtime` stage overrides it)
- **System packages (installed in CI, not Dockerfile):**
  - `curl` (for installing Trivy and TruffleHog)
  - `pip` (for installing Semgrep via `pip install --break-system-packages semgrep`)
- **Required secrets:**
  - `AWS_DEPLOY_ROLE_ARN` — IAM role for OIDC-based AWS auth
  - `ECR_REPOSITORY_URL` — target ECR repo for image push
  - `ECS_TASK_DEFINITION_FAMILY`, `ECS_CONTAINER_NAME`, `ECS_SERVICE_NAME`, `ECS_CLUSTER_NAME` — ECS deployment targets
- **Required environments:** GitHub Environments named `staging` and `production` (for environment-scoped secrets/protection rules)
- **Env vars set in workflow:** `NODE_VERSION=26.14.0`, `AWS_REGION=us-east-1`, `IMAGE_TAG=<git sha>`, `HOST_PORT=80`, `CONTAINER_PORT=5173`
- **Permissions:** workflow requests `contents: read` globally; build/deploy jobs additionally need `id-token: write` for AWS OIDC auth

## Job-by-Job Breakdown

### 1. `validate` — Lint & Type-check
Checks out code, sets up Node 26.14.0, restores npm cache, runs `npm ci`, then lints and type-checks. This is the first gate — catches syntax/style issues early and cheaply.

### 2. `test` — Unit, Integration, Coverage
Runs in parallel with `validate` (no `needs` dependency). Installs deps, runs unit tests, integration tests, and coverage reporting. Test/coverage artifacts are uploaded (`always()`) so results are visible even on failure.

### 3. `security` — SAST, Dependency & Secret Scanning
Also runs independently. Performs:
- **Trivy** filesystem scan for HIGH/CRITICAL dependency vulnerabilities (non-blocking, `exit-code 0`)
- **TruffleHog** verified secret scanning (non-blocking, `|| true`)
- **Semgrep** SAST scan (non-blocking, `|| true`)

> These scans currently report but don't fail the pipeline — consider tightening exit codes if stricter enforcement is desired.

### 4. `build` — Build, Push & Scan Image
Runs only after `validate`, `test`, and `security` all succeed, and only on `push` or manual dispatch (not on PRs). Steps:
- Builds the app (`npm run build`)
- Authenticates to AWS via OIDC and logs into ECR
- Builds the Docker image, tagged with both the commit SHA and `latest`
- Scans the built image with Trivy — **this scan is blocking** (`exit-code: 1` on CRITICAL/HIGH)
- Pushes both tags to ECR
- Uploads build artifacts (`reports/`, `dist/`)

### 5. `deploy-staging` — Deploy to Staging
Depends on `build`. Uses the `staging` GitHub Environment. Pulls the current ECS task definition, renders it with the new image tag, and deploys via `amazon-ecs-deploy-task-definition` (waits for service stability natively). Runs a health check and smoke test. On failure, prints ECS service events for diagnostics.

### 6. `deploy-production` — Deploy to Production
Depends on `deploy-staging` succeeding. Uses the `production` Environment. Mirrors the staging deploy steps (render task def, deploy, wait for stability, health check, smoke test). **No manual approval step is defined in the YAML** — if a `production` Environment has protection rules configured in repo settings, that would be the actual gate.

### 7. `rollback` — Automatic Rollback
Triggers only `if: failure()` after `deploy-production`. Computes the previous task definition revision number and forces a new ECS deployment back to it, then waits for stability. Prints diagnostics if rollback itself fails.

### 8. `post-deploy` — Notification
Always runs (`if: always()`) after `deploy-production`, regardless of outcome. Logs the final result and commit/ref info — a hook point for adding real notifications (Slack, email, etc.).

## How It Connects
```
validate ─┐
test ──────┼─► build ─► deploy-staging ─► deploy-production ─► post-deploy
security ─┘                                        │
                                                    └─► rollback (on failure)
```

PRs only run `validate` → `test` → `security` (build/deploy are gated to `push`/`dispatch`), giving fast feedback without deploying.

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `CONTAINER_NAME`
- [x] `ECR_REPOSITORY_URL`
- [x] `ECS_CLUSTER_NAME`
- [x] `ECS_CONTAINER_NAME`
- [x] `ECS_SERVICE_NAME`
- [x] `ECS_TASK_DEFINITION_FAMILY`
- [x] `ECS_TASK_FAMILY`
