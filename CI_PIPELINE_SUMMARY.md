# CI/CD Pipeline Walkthrough

This document explains the CI/CD pipeline for developers, covering each job's purpose, how stages connect, and what's required to run it.

## Prerequisites

### Runtime & Tooling
- **Node.js**: 26.14.0 (pinned in CI)
- **npm**: Required for dependency installation
- **Python/pip**: Required for security tools (ruff, semgrep)
- **Docker**: Required for image build and deployment
- **AWS CLI**: Required for SSM commands and EC2 operations

### Docker Image
- **Base Images**: `node:26.14.0-alpine` (build stage), `nginx:alpine` (runtime stage)
- **Exposed Port**: 80
- **Entrypoint**: `CMD ["nginx", "-g", "daemon off;"]`
- **Workdir**: `/app`

### Environment Variables
| Variable | Description |
|----------|-------------|
| `REGISTRY` | Container registry (default: `ghcr.io`) |
| `IMAGE_TAG` | Image tag (default: commit SHA) |
| `AWS_REGION` | AWS region for deployments |
| `HOST_PORT` | Host port for container (default: `80`) |
| `CONTAINER_PORT` | Container port (default: `80`) |
| `HEALTHCHECK_PATH` | Health check endpoint (default: `/`) |
| `PYTHON_VERSION` | Python version (default: `3.12`) |

### Required Secrets
| Secret | Purpose |
|--------|---------|
| `AWS_REGION` | AWS region for deployments |
| `AWS_DEPLOY_ROLE_ARN` | IAM role for AWS credential configuration |
| `EC2_INSTANCE_ID` | Target EC2 instance for deployment |
| `GHCR_USER` | GHCR username (falls back to `github.actor`) |
| `GHCR_TOKEN` | GHCR token (falls back to `GITHUB_TOKEN`) |
| `DEPLOYMENT_NAME` | Container/app name (default: `app`) |

### Infrastructure
- EC2 instance with SSM agent installed and configured
- IAM role with permissions for SSM commands and EC2 describe-instances
- Network access to GHCR for pulling images
- Port 80 open on EC2 security group

## Pipeline Overview

```
[Push/PR] → Validate → Test → Security → Build → Deploy-Staging → Deploy-Production → Post-Deploy
                                                          ↓ (on failure)
                                                        Rollback
```

## Job Details

### 1. Validate (lint & type-check)
- **Trigger**: All pushes and PRs to `main`
- **Purpose**: Ensure code quality and type safety
- **Steps**:
  - Checkout code
  - Setup Node.js 26.14.0 with npm cache
  - Install dependencies (`npm ci`)
  - Run lint (`npm run lint`)
  - Run TypeScript type-check (`npx tsc --noEmit`)
- **Why**: Catches style issues and type errors early before testing

### 2. Test (unit, integration, coverage)
- **Trigger**: All pushes and PRs to `main`
- **Depends on**: None (runs in parallel with Validate and Security)
- **Purpose**: Verify application functionality
- **Steps**:
  - Checkout and setup (same as Validate)
  - Run unit tests (`npm test`)
  - Run integration tests (`npm run test:integration`)
  - Generate coverage report (`npm run test:coverage`)
  - Upload coverage artifact (retained 7 days)
- **Why**: Ensures code works correctly and tracks test coverage

### 3. Security (SAST, deps, secrets)
- **Trigger**: All pushes and PRs to `main`
- **Depends on**: None (runs in parallel)
- **Purpose**: Identify security vulnerabilities
- **Steps**:
  - Checkout and setup
  - Install security tools (ruff, semgrep)
  - Dependency scan with Trivy (HIGH/CRITICAL severity)
  - Secret scan with TruffleHog (verified secrets only)
  - Code scan with Semgrep (auto config)
- **Why**: Prevents vulnerable code and secrets from reaching production

### 4. Build (build, push & scan image)
- **Trigger**: Pushes to `main` or manual dispatch (NOT on PRs)
- **Depends on**: Validate, Test, Security (all must pass)
- **Purpose**: Create and publish Docker image
- **Steps**:
  - Checkout and setup
  - Build application (`npm run build`)
  - Set up Docker Buildx
  - Login to GHCR
  - Build and push image with two tags: commit SHA and `latest`
  - Scan image with Trivy (HIGH/CRITICAL)
  - Upload build artifacts
- **Why**: Produces a deployable, security-scanned container image

### 5. Deploy-Staging
- **Trigger**: Pushes to `main` or manual dispatch
- **Depends on**: Build (successful)
- **Environment**: `staging`
- **Purpose**: Deploy to staging for validation
- **Steps**:
  - Configure AWS credentials via IAM role
  - Send SSM command to EC2 instance:
    - Install Docker if missing
    - Login to GHCR
    - Pull new image
    - Run container with blue-green pattern (new container first, then swap)
    - Health check on localhost
  - Verify health from GitHub runner via public IP
  - Upload artifacts
- **Why**: Validates deployment in a safe environment before production

### 6. Deploy-Production
- **Trigger**: Pushes to `main` or manual dispatch
- **Depends on**: Deploy-Staging (successful)
- **Environment**: `production`
- **Purpose**: Deploy to production
- **Steps**:
  - Same deployment pattern as staging
  - Health check against production instance
- **Why**: Delivers validated code to end users

### 7. Rollback (on production failure)
- **Trigger**: Only when Deploy-Production fails
- **Depends on**: Deploy-Production
- **Environment**: `production`
- **Purpose**: Restore previous working version
- **Steps**:
  - Get previous commit SHA (`HEAD~1`)
  - Pull previous image from GHCR
  - Stop and remove current container
  - Run previous image container
- **Why**: Minimizes downtime by automatically reverting to last known good version

### 8. Post-Deploy (notification & status)
- **Trigger**: Always runs after Deploy-Production (success or failure)
- **Depends on**: Deploy-Production
- **Purpose**: Verify deployment status
- **Steps**:
  - Check container status via SSM
  - Verify health check endpoint
  - Output container details and health status
- **Why**: Provides final verification and visibility into deployment health

## Key Design Decisions

- **Blue-green deployment**: New container starts alongside old, health-checked, then old is stopped — minimizes downtime
- **Parallel validation**: Validate, Test, and Security run concurrently to speed up feedback
- **Automatic rollback**: Production failures trigger immediate rollback to previous commit's image
- **SSM-based deployment**: Uses AWS SSM to execute commands on EC2 without SSH
- **Image tagging**: Both commit SHA (for traceability) and `latest` (for convenience) tags are pushed

## Notes for Developers

- PRs only trigger Validate, Test, and Security — no builds or deployments
- Pushes to `main` trigger the full pipeline including production deployment
- The `workflow_dispatch` trigger allows manual pipeline execution
- Concurrency is limited per workflow and ref — new runs cancel in-progress ones
- All jobs have a 30-minute timeout
- Coverage and build artifacts are uploaded for 7 days retention

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
