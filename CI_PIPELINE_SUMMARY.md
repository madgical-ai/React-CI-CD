# CI/CD Pipeline Walkthrough

This document explains the CI/CD pipeline defined in `.github/workflows/ci-cd.yml`. It covers each job, its purpose, and how the stages connect.

## Prerequisites

Before the pipeline can run successfully, the following must be in place:

- **Runtime & Tooling**:
  - Node.js version `26.14.0` (set via `NODE_VERSION` env var).
  - npm (comes with Node.js).
  - Docker (for building and running containers).
  - AWS CLI (for SSM and EC2 commands).
  - `jq` (for JSON processing in deployment scripts).
  - `curl` or `wget` (for health checks).

- **Docker Base Images** (from Dockerfile):
  - `node:26.14.0-alpine` (build stage).
  - `nginx:alpine` (runtime stage).

- **System Packages** (installed on the target EC2 instance during deployment):
  - Docker (installed automatically if missing, using `dnf`, `yum`, or `apt-get`).

- **Exposed Ports**:
  - Container port `80` (set via `CONTAINER_PORT`).
  - Host port `80` (set via `HOST_PORT`).

- **Environment Variables** (defined in the workflow):
  - `REGISTRY` = `ghcr.io`
  - `IMAGE_TAG` = commit SHA
  - `AWS_REGION` = `us-east-1`
  - `HOST_PORT` = `80`
  - `CONTAINER_PORT` = `80`
  - `HEALTHCHECK_PATH` = `/`
  - `NODE_VERSION` = `26.14.0`

- **Required Secrets** (must be configured in GitHub repository settings):
  - `GITHUB_TOKEN` (automatically provided, used for GHCR login).
  - `AWS_DEPLOY_ROLE_ARN` — IAM role ARN for AWS credentials.
  - `EC2_INSTANCE_ID` — ID of the EC2 instance for staging/production.
  - `GHCR_USER` (optional) — GHCR username for deployment; defaults to `github.actor`.
  - `GHCR_TOKEN` (optional) — GHCR token for deployment; defaults to `GITHUB_TOKEN`.
  - `DEPLOYMENT_NAME` (optional) — container name; defaults to `app`.

- **Build Args** (from Dockerfile):
  - None explicitly defined in the provided Dockerfile context.

## Pipeline Overview

The pipeline is triggered on pushes and pull requests to the `main` branch, and can also be manually triggered via `workflow_dispatch`. It uses a concurrency group to cancel in-progress runs for the same branch.

### Job: `validate`
- **Purpose**: Ensure code quality and type safety.
- **Steps**:
  1. Checkout code.
  2. Set up Node.js 26.14.0 with npm cache.
  3. Install dependencies with `npm ci`.
  4. Run linting (`npm run lint`).
  5. Run TypeScript type-check (`npx tsc --noEmit`).
- **Why**: Catches style issues and type errors early.

### Job: `test`
- **Purpose**: Run unit, integration tests, and generate coverage.
- **Steps**:
  1. Checkout and setup Node.js.
  2. Install dependencies.
  3. Run unit tests (`npm test`).
  4. Run integration tests (`npm run test:integration`).
  5. Run coverage (`npm run test:coverage`).
  6. Upload coverage report as an artifact (retained 7 days).
- **Why**: Verifies functionality and tracks test coverage.

### Job: `security`
- **Purpose**: Scan for vulnerabilities and secrets.
- **Steps**:
  1. Checkout and setup Node.js.
  2. Install dependencies.
  3. Run `npm audit` (high severity) and Trivy filesystem scan (HIGH/CRITICAL).
  4. Run TruffleHog secret scan (verified secrets only).
  5. Install and run Semgrep for static code analysis.
- **Why**: Identifies security issues before deployment.

### Job: `build` (depends on `validate`, `test`, `security`)
- **Purpose**: Build, push, and scan the Docker image.
- **Triggers**: Only on push to `main` or manual dispatch (not on PRs).
- **Steps**:
  1. Checkout and setup Node.js.
  2. Install dependencies.
  3. Run `npm run build` to produce build artifacts.
  4. Set up Docker Buildx.
  5. Log in to GHCR using `GITHUB_TOKEN`.
  6. Compute lowercase image repository name.
  7. Build and push Docker image with tags: `:sha` and `:latest`.
  8. Scan the pushed image with Trivy (HIGH/CRITICAL severity, exit on failure).
  9. Upload build artifacts (reports, dist).
- **Why**: Produces a container image and ensures it's clean.

### Job: `deploy-staging` (depends on `build`)
- **Purpose**: Deploy the image to a staging EC2 instance.
- **Triggers**: Same as build.
- **Steps**:
  1. Checkout code.
  2. Configure AWS credentials using `AWS_DEPLOY_ROLE_ARN`.
  3. Send an SSM command to the EC2 instance that:
     - Installs Docker if missing.
     - Pulls the image from GHCR.
     - Runs a new container with a temporary name.
     - Performs a health check inside the container.
     - Stops and removes the old container.
     - Starts the new container with the correct name and port mapping.
  4. Wait for SSM command to complete (up to 5 minutes).
  5. Perform a health check against the public IP of the instance.
  6. Upload artifacts.
- **Why**: Validates deployment in a staging environment.

### Job: `deploy-production` (depends on `deploy-staging`)
- **Purpose**: Deploy the same image to production.
- **Steps**: Similar to staging deployment, but with a production comment.
- **Why**: Promotes the tested image to production.

### Job: `rollback` (depends on `deploy-production`, runs on failure)
- **Purpose**: Automatically rollback to the previous commit's image if production deployment fails.
- **Steps**:
  1. Checkout with depth 2 to get previous commit SHA.
  2. Configure AWS credentials.
  3. Send SSM command to pull the previous image and restart the container.
  4. Wait for completion and verify health.
- **Why**: Minimizes downtime by reverting to the last known good image.

### Job: `post-deploy` (depends on `deploy-production`, runs always)
- **Purpose**: Verify container status and print pipeline summary.
- **Steps**:
  1. Checkout and configure AWS credentials.
  2. Send SSM command to check container status (docker ps and inspect).
  3. Print pipeline summary (status, commit, run URL).
- **Why**: Provides final verification and visibility.

## Stage Connections

- **PRs**: Only `validate`, `test`, and `security` run.
- **Push to main / manual**: All jobs run in sequence: `validate` → `test` → `security` → `build` → `deploy-staging` → `deploy-production` → `post-deploy`. If `deploy-production` fails, `rollback` runs.
- **Concurrency**: Cancels in-progress runs for the same branch to avoid overlapping deployments.

## Notes

- The pipeline uses `if: ${{ env.ACT != 'true' }}` to skip certain steps when running locally with Act.
- The deployment scripts assume the EC2 instance has internet access to pull images from GHCR.
- Health checks use `curl` or `wget` inside the container; ensure the runtime image includes them.
- Secrets are referenced directly in shell commands; ensure they are properly configured and protected.

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
