# CI/CD Pipeline Walkthrough

This document explains the CI/CD pipeline for developers, covering each job's purpose, how stages connect, and what's needed to run it.

## Prerequisites

### Runtime & Tooling
- **Node.js**: `26.14.0` (pinned via `NODE_VERSION` env var)
- **npm**: Required for dependency installation (`npm ci`)
- **Docker**: Required for image build and deployment (installed on EC2 if missing)
- **AWS CLI**: Required for SSM commands and EC2 queries
- **jq**: Required for JSON construction in deployment scripts

### Docker Base Images
- **Build stage**: `node:26.14.0-alpine`
- **Runtime stage**: `nginx:alpine`
- **Exposed port**: `80`
- **Entrypoint**: `nginx -g daemon off;`

### System Packages (on EC2 instances)
- Docker (installed automatically if missing via dnf/yum/apt-get)
- curl or wget (for health checks)

### Environment Variables
| Variable | Default | Purpose |
|----------|---------|---------|
| `REGISTRY` | `ghcr.io` | Container registry |
| `IMAGE_TAG` | `github.sha` | Image tag for builds |
| `AWS_REGION` | `us-east-1` | AWS region for deployments |
| `HOST_PORT` | `80` | Host port for container mapping |
| `CONTAINER_PORT` | `80` | Container port |
| `HEALTHCHECK_PATH` | `/` | Health check endpoint |
| `NODE_VERSION` | `26.14.0` | Node.js version |

### Required Secrets
| Secret | Purpose |
|--------|---------|
| `AWS_DEPLOY_ROLE_ARN` | IAM role for AWS credentials (OIDC) |
| `EC2_INSTANCE_ID` | Target EC2 instance for deployment |
| `DEPLOYMENT_NAME` | Container/app name (default: `app`) |
| `GHCR_USER` | GHCR username (falls back to `github.actor`) |
| `GHCR_TOKEN` | GHCR token (falls back to `GITHUB_TOKEN`) |

### Permissions
- **Contents**: read
- **Packages**: write (for GHCR push)
- **ID-Token**: write (for AWS OIDC authentication)

---

## Pipeline Stages

### 1. Validate
**Purpose**: Ensure code quality before proceeding.
- Runs `npm run lint` and `npx tsc --noEmit`
- Uses npm cache for faster dependency installation
- Fails pipeline if lint or type errors are found

### 2. Test
**Purpose**: Verify application functionality.
- Runs unit tests (`npm test`)
- Runs integration tests (`npm run test:integration`) – **non-blocking** (`|| true`)
- Generates coverage report (`npm run test:coverage`) – **non-blocking**
- Uploads coverage report as artifact

### 3. Security
**Purpose**: Identify vulnerabilities and secrets.
- **Trivy**: Filesystem scan for HIGH/CRITICAL vulnerabilities (blocking)
- **TruffleHog**: Secret detection (blocking, only verified secrets)
- **Semgrep**: SAST scan using auto rules

### 4. Build
**Purpose**: Create and publish Docker image.
- **Trigger**: Only on `push` to `main`
- **Dependencies**: Requires validate, test, and security to pass
- Builds Docker image using Buildx
- Pushes to GHCR with two tags: `${{ github.sha }}` and `latest`
- Scans built image with Trivy (HIGH/CRITICAL blocking)
- Uploads build artifacts (reports, dist)

### 5. Deploy-Staging
**Purpose**: Deploy to staging environment.
- **Trigger**: Only on `push` to `main`
- **Dependencies**: Requires build to succeed
- Uses AWS SSM to run deployment commands on EC2
- Deployment strategy: blue-green (starts new container, health-checks, then swaps)
- Performs HTTP health check against staging instance

### 6. Deploy-Production
**Purpose**: Deploy to production environment.
- **Trigger**: Only on `push` to `main`
- **Dependencies**: Requires staging deployment to succeed
- Same deployment strategy as staging
- Performs HTTP health check against production instance

### 7. Rollback
**Purpose**: Automatic recovery from failed production deployment.
- **Trigger**: Only when `deploy-production` fails
- **Dependencies**: Requires deploy-production to have failed
- Fetches previous commit SHA (`HEAD~1`)
- Deploys previous image tag to production
- No health check performed after rollback

### 8. Post-Deploy
**Purpose**: Verify production deployment health.
- **Trigger**: Only when deploy-production succeeds
- **Dependencies**: Requires deploy-production success
- Checks container status and health via SSM
- Reports container details (name, status, ports)

---

## How Stages Connect

```
[Validate] → [Test] → [Security] → [Build] → [Deploy-Staging] → [Deploy-Production] → [Post-Deploy]
                                                              ↓ (on failure)
                                                          [Rollback]
```

- **PRs**: Only validate, test, and security run
- **Push to main**: Full pipeline runs
- **Concurrency**: Only one pipeline runs per branch/ref; new runs cancel in-progress ones

## Important Notes

- Integration tests and coverage are **non-blocking** – they won't fail the pipeline
- Deployments use **blue-green strategy** with health checks before container swap
- Rollback deploys the **previous commit's image** – ensure it exists in GHCR
- All deployment commands run via **AWS SSM** on the target EC2 instance
- Health checks use **HTTP** – ensure security groups allow inbound traffic on port 80

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
