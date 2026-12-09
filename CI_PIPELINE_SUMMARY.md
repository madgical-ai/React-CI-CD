# CI/CD Pipeline Walkthrough

This document explains the CI/CD pipeline for developers, covering each job's purpose, how stages connect, and what's required to run it.

## Prerequisites

### Runtime & Tooling
- **Node.js**: v26.14.0 (pinned in workflow)
- **npm**: Required for dependency installation and scripts
- **Docker**: Required for building and pushing images
- **Python/pip**: Required for installing security tools (ruff, semgrep)

### Docker Base Images
- **Build stage**: `node:26.14.0-alpine`
- **Runtime stage**: `nginx:alpine`
- **Exposed Port**: 80
- **Container command**: `nginx -g daemon off;`

### System Packages (on EC2 instances)
- Docker (installed automatically via dnf/yum/apt-get if missing)
- curl or wget (for health checks)
- jq (for JSON parsing)

### Required Environment Variables
| Variable | Description |
|----------|-------------|
| `REGISTRY` | Container registry (default: `ghcr.io`) |
| `AWS_REGION` | AWS region (default: `us-east-1`) |
| `HOST_PORT` | Host port for container (default: `80`) |
| `CONTAINER_PORT` | Container port (default: `80`) |
| `HEALTHCHECK_PATH` | Health check endpoint (default: `/`) |
| `PYTHON_VERSION` | Python version (default: `3.12`) |

### Required GitHub Secrets
- `AWS_DEPLOY_ROLE_ARN`: IAM role ARN for AWS credentials
- `EC2_INSTANCE_ID`: Target EC2 instance ID for deployment
- `DEPLOYMENT_NAME`: Application/container name
- `GHCR_USER` (optional): GHCR username (defaults to repo owner)
- `GHCR_TOKEN` (optional): GHCR token (defaults to `GITHUB_TOKEN`)

### GitHub Permissions
- `contents: read` (default)
- `packages: write` (for build/deploy jobs)
- `id-token: write` (for AWS credential configuration)

---

## Pipeline Stages

### 1. Validate
**Purpose**: Ensure code quality and type safety
- Runs ESLint for linting
- Runs TypeScript compiler (`tsc --noEmit`) for type checking
- **Triggers**: All pushes and PRs to `main`

### 2. Test
**Purpose**: Verify application functionality
- Runs unit tests (`npm test`)
- Runs integration tests (`npm run test:integration`) — failures don't block pipeline
- Generates coverage report (`npm run test:coverage`) — failures don't block pipeline
- Uploads coverage report as artifact (retained 7 days)
- **Triggers**: All pushes and PRs to `main`

### 3. Security
**Purpose**: Identify vulnerabilities and secrets
- **Dependency scan**: Trivy filesystem scan (HIGH/CRITICAL severity)
- **Secret scan**: TruffleHog (only verified secrets, fails on detection)
- **Code scan**: Semgrep with auto config
- **Triggers**: All pushes and PRs to `main`

### 4. Build
**Purpose**: Create and publish Docker image
- **Depends on**: validate, test, security (all must pass)
- **Triggers**: Only on push to `main` or manual dispatch
- Builds Docker image using Dockerfile
- Pushes to GHCR with two tags: commit SHA and `latest`
- Scans built image with Trivy (HIGH/CRITICAL)
- Uploads build artifacts (reports, dist)

### 5. Deploy-Staging
**Purpose**: Deploy to staging environment
- **Depends on**: build
- **Triggers**: Only on push to `main` or manual dispatch
- Uses AWS SSM to run Docker commands on staging EC2 instance
- Deploys container with restart policy (`unless-stopped`)
- Performs health check against public IP (15 attempts, 5s apart)
- **Environment**: `staging` (requires approval if configured)

### 6. Deploy-Production
**Purpose**: Deploy to production environment
- **Depends on**: deploy-staging (must succeed)
- **Triggers**: Only on push to `main` or manual dispatch
- Same deployment mechanism as staging via AWS SSM
- Performs health check against public IP
- **Environment**: `production` (requires approval if configured)

### 7. Rollback
**Purpose**: Automatic recovery on production failure
- **Depends on**: deploy-production
- **Triggers**: Runs only if deploy-production fails
- Fetches previous commit SHA (`HEAD~1`)
- Pulls previous image from GHCR and redeploys
- **Environment**: `production`

### 8. Post-Deploy
**Purpose**: Verify deployment status
- **Depends on**: deploy-production
- **Triggers**: Always runs (success or failure)
- Checks container status via AWS SSM
- Outputs container details (name, status, ports)
- **Environment**: `production`

---

## How Stages Connect

```
[Validate] → [Test] → [Security] → [Build] → [Deploy-Staging] → [Deploy-Production] → [Post-Deploy]
                                                              ↓ (on failure)
                                                          [Rollback]
```

- **PRs**: Only run validate, test, and security jobs
- **Push to main**: Full pipeline runs (validate → test → security → build → deploy-staging → deploy-production → post-deploy)
- **Manual dispatch**: Same as push to main
- **Concurrency**: Cancels in-progress runs for the same branch/PR

## Deployment Mechanism

Deployments use AWS Systems Manager (SSM) to execute commands on EC2 instances:
1. Configure AWS credentials via OIDC role assumption
2. Send shell commands via SSM `AWS-RunShellScript` document
3. Commands install Docker (if needed), pull image, and run container
4. Poll SSM command status until completion
5. Verify deployment via HTTP health checks

## Notes for Developers

- Integration tests and coverage failures don't block the pipeline (use `|| true`)
- Lint and secret scans are skipped when running locally with `act`
- Images are tagged with commit SHA for traceability
- Rollback only goes back one commit — ensure previous images exist
- Health checks require the app to respond on port 80 with 2xx status

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
