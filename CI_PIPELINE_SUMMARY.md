# CI/CD Pipeline Walkthrough

This document explains the CI/CD pipeline for developers working on this repository.

## Prerequisites

### Runtime & Tooling
- **Node.js**: `26.14.0` (pinned via `NODE_VERSION` env var)
- **npm**: Required for dependency installation (`npm ci`)
- **Docker**: Required for building and running the container
- **AWS CLI**: Required for SSM commands and EC2 operations

### Docker Base Images
- **Build stage**: `node:26.14.0-alpine`
- **Runtime stage**: `nginx:alpine`

### Exposed Ports
- **Container port**: `80` (mapped to host port `80` by default)

### Required Environment Variables
| Variable | Description |
|----------|-------------|
| `REGISTRY` | Container registry (default: `ghcr.io`) |
| `IMAGE_TAG` | Image tag (default: GitHub SHA) |
| `AWS_REGION` | AWS region for deployments |
| `HOST_PORT` | Host port mapping (default: `80`) |
| `CONTAINER_PORT` | Container port (default: `80`) |
| `HEALTHCHECK_PATH` | Health check endpoint (default: `/`) |
| `NODE_VERSION` | Node.js version (default: `26.14.0`) |

### Required GitHub Secrets
| Secret | Purpose |
|--------|---------|
| `AWS_REGION` | AWS region for deployments |
| `AWS_DEPLOY_ROLE_ARN` | IAM role ARN for AWS credential configuration |
| `EC2_INSTANCE_ID` | EC2 instance ID for staging/production |
| `DEPLOYMENT_NAME` | Container name used for deployment |
| `GHCR_USER` | GHCR username (falls back to `github.actor`) |
| `GHCR_TOKEN` | GHCR token (falls back to `GITHUB_TOKEN`) |

### System Packages (installed on EC2 during deploy)
- `docker` (installed automatically if missing)
- `curl` or `wget` (for health checks)

## Pipeline Overview

```
┌──────────┐   ┌──────┐   ┌──────────┐   ┌───────┐   ┌───────────────┐   ┌──────────────────┐   ┌──────────┐   ┌────────────┐
│ Validate │ → │ Test │ → │ Security │ → │ Build │ → │ Deploy Staging │ → │ Deploy Production │ → │ Rollback │ → │ Post-deploy │
└──────────┘   └──────┘   └──────────┘   └───────┘   └───────────────┘   └──────────────────┘   └──────────┘   └────────────┘
```

## Job Details

### 1. Validate
**Purpose**: Ensure code quality before proceeding.
- Runs `npm ci` to install dependencies
- Executes `npm run lint` (skipped in local `act` runs)
- Runs TypeScript type-checking with `npx tsc --noEmit`

### 2. Test
**Purpose**: Verify application correctness.
- Runs unit tests via `npm test` (skipped in local `act` runs)
- Runs integration tests via `npx vitest run --config vitest.integration.config.ts`
- Generates coverage report via `npx vitest run --coverage` (skipped in local `act` runs)
- Uploads coverage report as artifact

### 3. Security
**Purpose**: Identify vulnerabilities and secrets.
- Installs security tools: `ruff`, `semgrep`
- Scans dependencies with `trivy fs` (HIGH/CRITICAL severity)
- Scans for secrets with `trufflehog` (only verified secrets, fails on detection)
- Runs SAST with `semgrep --config=auto`

### 4. Build
**Purpose**: Build and publish container image.
- **Depends on**: Validate, Test, Security (all must pass)
- **Triggered by**: Push to `main` or manual dispatch
- Runs `npm run build` to compile the application
- Sets up Docker Buildx
- Logs into GHCR
- Builds and pushes image with two tags:
  - `ghcr.io/<repo>:<commit-sha>`
  - `ghcr.io/<repo>:latest`
- Scans built image with Trivy (HIGH/CRITICAL)
- Uploads build artifacts

### 5. Deploy Staging
**Purpose**: Deploy to staging environment.
- **Depends on**: Build
- Configures AWS credentials via OIDC role assumption
- Sends SSM command to EC2 instance to:
  1. Install Docker if missing
  2. Pull the new image
  3. Run a temporary container for health check
  4. Stop and remove old container
  5. Start new container with `--restart unless-stopped`
  6. Map host port to container port
- Performs health check against `http://<instance-ip>:<host-port><healthcheck-path>`
- Waits up to 5 minutes for health check to pass

### 6. Deploy Production
**Purpose**: Deploy to production environment.
- **Depends on**: Deploy Staging (must succeed)
- Same deployment process as staging
- Performs health check against production instance

### 7. Rollback
**Purpose**: Recover from failed production deployment.
- **Triggered by**: Failure in deploy-production job
- Uses `HEAD~1` commit SHA as the image tag
- Pulls previous image and restarts container
- Does NOT perform health check (assumes previous version was working)

### 8. Post-deploy
**Purpose**: Verify deployment status.
- **Triggered by**: deploy-production completion (always runs, even on failure)
- Checks container status via SSM
- Outputs container name, status, and port mapping
- Skipped in local `act` runs

## Key Design Decisions

1. **Concurrency control**: Cancels in-progress runs for the same branch/ref to avoid conflicts
2. **Automatic rollback**: Production failures trigger automatic rollback to previous commit
3. **Blue-green style deploy**: Uses a temporary container (`<app>-new`) for health check before swapping
4. **Image tagging**: Uses commit SHA for traceability and `latest` for convenience
5. **Security gates**: All security scans must pass before build/deploy
6. **OIDC authentication**: Uses AWS role assumption instead of long-lived credentials

## Local Development with `act`

Some steps are skipped when running locally with `act` (when `ACT=true`):
- Lint
- Unit tests
- Coverage
- Secret scanning
- Post-deploy status check

This allows faster local iteration while still testing core functionality.

## Troubleshooting

- **SSM command timeout**: Check EC2 instance connectivity and SSM agent status
- **Health check failure**: Verify the app listens on port 80 and responds at the health check path
- **Image pull failure**: Ensure GHCR credentials are valid and image exists
- **Rollback failure**: Verify previous commit SHA image exists in GHCR

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
