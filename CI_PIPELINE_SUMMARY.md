# CI/CD Pipeline Walkthrough

This document explains the CI/CD pipeline defined in `.github/workflows/ci-cd.yml`. The pipeline automates validation, testing, security scanning, container build, and deployment to staging and production environments.

## Prerequisites

Before the pipeline can run successfully, the following must be in place:

- **Runtime**: Node.js version `26.14.0` (used for build and test jobs).
- **Docker base images**: `node:26.14.0-alpine` (build stage) and `nginx:alpine` (runtime stage).
- **System packages**: The EC2 instances must have `curl` or `wget` for health checks, and `docker` (installed automatically if missing).
- **Exposed ports**: Container port `80` (and host port `80` by default).
- **Environment variables**: `AWS_REGION` (set from secret), `HOST_PORT` (default `80`), `CONTAINER_PORT` (default `80`), `HEALTHCHECK_PATH` (default `/`), `NODE_VERSION` (default `26.14.0`).
- **Secrets**:
  - `AWS_REGION` – AWS region for deployments.
  - `AWS_DEPLOY_ROLE_ARN` – IAM role ARN for AWS credentials.
  - `EC2_INSTANCE_ID` – EC2 instance ID for staging/production.
  - `GHCR_USER` and `GHCR_TOKEN` – for Docker login (fallback to `github.actor` and `GITHUB_TOKEN`).
  - `DEPLOYMENT_NAME` – optional, container name (default `app`).
- **Build args**: None explicitly, but the Dockerfile may require build-time variables.

## Pipeline Overview

The pipeline consists of the following jobs, executed in order:

1. **validate** – Lint and type-check the code.
2. **test** – Run unit, integration tests, and coverage.
3. **security** – Scan dependencies, secrets, and code for vulnerabilities.
4. **build** – Build and push Docker image to GHCR, then scan the image.
5. **deploy-staging** – Deploy to staging EC2 instance.
6. **deploy-production** – Deploy to production EC2 instance.
7. **rollback** – Rollback to previous image if production deploy fails.
8. **post-deploy** – Check container status and health after deployment.

## Job Details

### 1. Validate
- **Purpose**: Ensure code quality and type safety.
- **Steps**:
  - Checkout code.
  - Setup Node.js with npm cache.
  - Install dependencies (`npm ci`).
  - Run `npm run lint`.
  - Run `npx tsc --noEmit` for type-checking.
- **Triggers**: Runs on every push/PR to `main`.

### 2. Test
- **Purpose**: Run unit and integration tests, and generate coverage.
- **Steps**:
  - Checkout, setup Node, install dependencies.
  - Run `npm test` (unit tests).
  - Run `npm run test:integration` (integration tests, failures ignored).
  - Run `npm run test:coverage` (coverage, failures ignored).
  - Upload test artifacts (coverage and test-results) for 7 days.
- **Note**: Integration and coverage failures are ignored (`|| true`), so they won't fail the pipeline.

### 3. Security
- **Purpose**: Scan for vulnerabilities and secrets.
- **Steps**:
  - Checkout, setup Node, install dependencies.
  - **Dependency scan**: Trivy scans the filesystem for HIGH/CRITICAL vulnerabilities; fails if any found.
  - **Secret scan**: TruffleHog scans for verified secrets; fails if any found.
  - **Code scan**: Semgrep runs with auto config to detect code issues.
- **Note**: Semgrep is installed via pip; ensure Python/pip is available on the runner.

### 4. Build
- **Purpose**: Build and push Docker image, then scan it.
- **Prerequisites**: Runs only after validate, test, and security succeed, and only on push to main or manual dispatch.
- **Steps**:
  - Checkout, setup Node, install dependencies.
  - Run `npm run build` to build the application.
  - Set up Docker Buildx.
  - Log in to GHCR using `GITHUB_TOKEN`.
  - Build and push image with tags: `sha-<commit>` and `latest`.
  - Scan the built image with Trivy for HIGH/CRITICAL vulnerabilities; fails if any found.
  - Upload build artifacts (reports, dist).

### 5. Deploy to Staging
- **Purpose**: Deploy the built image to a staging EC2 instance.
- **Prerequisites**: Build job must succeed.
- **Steps**:
  - Checkout, configure AWS credentials using `AWS_DEPLOY_ROLE_ARN`.
  - Use AWS SSM to run a shell script on the EC2 instance that:
    - Installs Docker if missing.
    - Logs in to GHCR.
    - Pulls the image.
    - Runs a new container (temporary) and checks health.
    - Stops and removes the old container.
    - Starts the new container with restart policy and port mapping.
  - Wait for SSM command to complete.
  - Perform a health check by curling the instance's public IP on the configured port.
- **Note**: The script uses `curl` or `wget` inside the container for health check; ensure they are available in the image.

### 6. Deploy to Production
- **Purpose**: Deploy the same image to a production EC2 instance.
- **Prerequisites**: Staging deployment must succeed.
- **Steps**: Same as staging, but for production.
- **Note**: This job runs automatically after staging; there is no manual approval gate.

### 7. Rollback
- **Purpose**: Automatically rollback to the previous image if production deployment fails.
- **Triggers**: Runs if `deploy-production` fails.
- **Steps**:
  - Get the previous commit SHA (`HEAD~1`).
  - Pull the image tagged with that SHA.
  - Stop and remove the current container.
  - Start a new container with the previous image.
  - Perform a health check.
- **Note**: If the previous commit was not built/pushed, this job will fail.

### 8. Post-deploy
- **Purpose**: Verify container status and health after deployment.
- **Triggers**: Runs after `deploy-production` (always, even if it fails).
- **Steps**:
  - Use SSM to run `docker ps` and a health check on the instance.
  - Output the container status and health check result.
- **Note**: This job is informational; it does not fail the pipeline unless the SSM command fails.

## How Stages Connect

The pipeline is linear: validate → test → security → build → deploy-staging → deploy-production → post-deploy. The rollback job is a fallback that runs only if production deployment fails. Each job depends on the previous one, ensuring that only code that passes all checks is deployed.

## Environment Variables & Secrets

- **Environment variables** are defined at the top of the workflow and can be overridden via repository settings.
- **Secrets** must be configured in the GitHub repository settings. The pipeline uses:
  - `AWS_REGION`
  - `AWS_DEPLOY_ROLE_ARN`
  - `EC2_INSTANCE_ID`
  - `GHCR_USER` (optional)
  - `GHCR_TOKEN` (optional)
  - `DEPLOYMENT_NAME` (optional)

## Troubleshooting

- **Deployment fails**: Check SSM command output in the job logs. Ensure the EC2 instance has SSM agent installed and the IAM role allows SSM commands.
- **Health check fails**: Verify the app is listening on port 80 and the health check path is correct.
- **Image scan fails**: Fix HIGH/CRITICAL vulnerabilities in the image or dependencies.
- **Rollback fails**: Ensure the previous commit's image exists in GHCR.

For any issues, review the job logs and the AWS SSM command output for detailed error messages.

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
