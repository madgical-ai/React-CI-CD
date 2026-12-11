# CI/CD Pipeline Walkthrough

This document explains the complete CI/CD pipeline for developers working on this project.

## Prerequisites

### Runtime & Toolchain
- **Node.js**: 20.18.0 (used for build, test, and validation)
- **Python**: Required for security scanners (ruff, semgrep)
- **Docker**: Required for container builds and deployments
- **npm**: Package manager with lockfile (`npm ci`)

### Docker Configuration
- **Base Images**: 
  - Build stage: `node:26.14.0-alpine`
  - Runtime stage: `nginx:alpine`
- **Exposed Port**: 80
- **Entrypoint**: `nginx -g daemon off;`
- **Workdir**: `/app`

### Environment Variables
- `REGISTRY`: Container registry (default: `ghcr.io`)
- `IMAGE_TAG`: Image tag (default: GitHub SHA)
- `AWS_REGION`: AWS region (default: `us-east-1`)
- `HOST_PORT`: Host port mapping (default: `80`)
- `CONTAINER_PORT`: Container port (default: `80`)
- `HEALTHCHECK_PATH`: Health check endpoint (default: `/`)
- `PYTHON_VERSION`: Python version (default: `3.12`)

### Required Secrets
- `AWS_DEPLOY_ROLE_ARN`: IAM role ARN for AWS deployments
- `EC2_INSTANCE_ID`: Target EC2 instance for deployment
- `DEPLOYMENT_NAME`: Container/app name for deployment
- `GHCR_USER`: GitHub Container Registry username (optional)
- `GHCR_TOKEN`: GitHub Container Registry token (optional)

### Infrastructure Requirements
- EC2 instances with SSM agent installed and registered
- AWS IAM role with permissions for SSM SendCommand and EC2 access
- GitHub Actions runner with Docker support

## Pipeline Stages

### 1. Validate (Lint & Type-Check)
**Purpose**: Ensure code quality and type safety before proceeding.

- Checks out the repository
- Sets up Node.js 20.18.0 with npm caching
- Installs dependencies using `npm ci`
- Runs ESLint for code style and potential errors
- Runs TypeScript compiler with `--noEmit` for type checking

### 2. Test (Unit, Integration, Coverage)
**Purpose**: Verify application functionality and measure test coverage.

- Runs unit tests via `npm test`
- Executes integration tests via `npm run test:integration`
- Generates coverage report via `npm run test:coverage`
- Uploads coverage report as artifact (retained 7 days)

### 3. Security Scan
**Purpose**: Identify vulnerabilities, secrets, and code issues.

- **Dependency Scan**: Trivy filesystem scan for HIGH/CRITICAL vulnerabilities
- **Secret Scan**: TruffleHog scans for verified secrets in the filesystem
- **Code Scan**: Semgrep with auto-configuration for SAST analysis

### 4. Build (Docker Image)
**Purpose**: Create, push, and scan the production Docker image.

**Prerequisites**: Passes validate, test, and security stages
**Trigger**: Only on push to main or manual dispatch

- Builds the application with `npm run build`
- Sets up Docker Buildx for multi-platform builds
- Authenticates to GitHub Container Registry (GHCR)
- Builds and pushes image with two tags:
  - `ghcr.io/{repo}:{commit-sha}`
  - `ghcr.io/{repo}:latest`
- Uses GitHub Actions cache for faster builds
- Scans the built image for CRITICAL/HIGH vulnerabilities
- Uploads build artifacts (reports, dist)

### 5. Deploy to Staging
**Purpose**: Deploy the built image to staging environment.

**Prerequisites**: Build stage completed successfully

- Configures AWS credentials using OIDC role assumption
- Sends SSM command to staging EC2 instance
- Deployment process:
  1. Installs Docker if not present
  2. Pulls the new image from GHCR
  3. Runs container as `{app}-new` with health check
  4. Verifies health endpoint responds
  5. Stops old container and starts new one as `{app}`
  6. Cleans up unused images
- Performs health check and smoke test via SSM

### 6. Deploy to Production
**Purpose**: Deploy the verified image to production.

**Prerequisites**: Staging deployment successful

- Same deployment process as staging
- Includes health check and smoke test
- Uses blue-green deployment pattern for zero-downtime

### 7. Rollback (On Failure)
**Purpose**: Automatically revert to previous working version.

**Trigger**: Only when production deployment fails

- Determines previous commit SHA (`HEAD~1`)
- Pulls the previous image from GHCR
- Stops current container and starts previous version
- Ensures container has `--restart unless-stopped` policy

### 8. Post-Deploy Notification
**Purpose**: Verify and report container status after deployment.

**Trigger**: Always runs after production deployment (success or failure)

- Checks container status and port mappings
- Displays container information in the pipeline output
- Provides visibility into the deployed state

## Pipeline Flow Diagram

```
[Validate] → [Test] → [Security] → [Build] → [Deploy-Staging] → [Deploy-Production]
                                                              ↓ (on failure)
                                                         [Rollback]
                                                              ↓
                                                         [Post-Deploy]
```

## Key Design Decisions

1. **Concurrency Control**: Cancels in-progress runs for the same branch to prevent conflicts
2. **Security First**: Multiple scanning layers before deployment
3. **Zero-Downtime**: Blue-green deployment with health checks
4. **Automatic Rollback**: Failed production deployments trigger automatic rollback
5. **Artifact Retention**: Coverage reports kept for 7 days, build artifacts uploaded for debugging

## Local Development Notes

- The pipeline uses `npm ci` which requires a committed `package-lock.json`
- Security scanners require Python 3.12+ and pip
- The `ACT` environment variable check allows local testing with act
- Docker builds require access to GHCR for base images

## Troubleshooting

- **SSM Command Failures**: Check EC2 instance has SSM agent and IAM permissions
- **Docker Login Issues**: Verify GHCR credentials and repository permissions
- **Health Check Failures**: Ensure application listens on port 80 and responds to `/`
- **Rollback Failures**: Verify previous image exists in GHCR with correct SHA tag

### Required GitHub Secrets

Auto-provisioned by this pipeline:
- [x] `AWS_DEPLOY_ROLE_ARN`
- [x] `AWS_REGION`
- [x] `DEPLOYMENT_NAME`
- [x] `EC2_INSTANCE_ID`
- [x] `GHCR_TOKEN`
- [x] `GHCR_USER`
