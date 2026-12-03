# Commit to Cloud: sample app

Sample repository for the workshop **From Commit to Cloud: Secure CI/CD on AWS with GitHub Actions**.

A small app, defined in **Terraform** and deployed by GitHub Actions with **OIDC**: no AWS access keys anywhere. Every job runs on an **AWS CodeBuild** runner.

- **Web page** (`frontend/`): a private Amazon S3 bucket behind Amazon CloudFront.
- **API** (`lambda/api/`): Amazon API Gateway HTTP API, AWS Lambda, Amazon DynamoDB and AWS Secrets Manager.
- **Optional:** the same page and API in one container (`container-app/`) on Amazon ECS Express Mode or Amazon EKS Auto Mode.

## Use it

1. Follow the workshop. You push this code to your own GitHub repository, then copy workflows from `workflow-templates/` into `.github/workflows/` as you go.
2. Finished versions of every file you change are in `solutions/`.

## Layout

| Path | Contents |
|---|---|
| `infra/settings.tfvars` | Your GitHub user and repository, with their numeric IDs |
| `infra/runner/` | The AWS CodeBuild runner (Module 1) |
| `infra/github-oidc/` | The OIDC provider and the GitHub roles (Modules 2, 4 and 5) |
| `infra/modules/github-oidc-role/` | A role GitHub can assume, pinned to `OWNER@OWNER_ID/REPO@REPO_ID` |
| `infra/app/` | The app, one copy per environment: `env/dev.s3.tfbackend`, `env/prod.s3.tfbackend` |
| `infra/containers/` | Resources for the optional container modules |
| `infra/*/tests/` | `terraform test` files. AWS is mocked, so they need no credentials. |
| `frontend/` | The web page: `index.html`, `app.js`, `styles.css`. It reads the API URL from `config.json`. |
| `lambda/api/` | API code |
| `workflow-templates/` | Starter workflows (with 🎯 challenges) |
| `container-app/`, `k8s/` | Runs `frontend/` and `lambda/api/` in one container, and the Kubernetes manifests (optional modules). Build from the repository root: `docker build -f container-app/Dockerfile .` |
| `scripts/install-terraform.sh` | Installs a pinned Terraform, after checking HashiCorp's signature and the checksum |
| `scripts/catch-up.sh <module>` | Catch up to the start of a module: copies the finished files of every earlier challenge from `solutions/catch-up/` |
| `solutions/` | Solutions for every challenge |

## How Terraform runs

- **State:** S3 bucket `commit-to-cloud-tfstate-<account>-<region>`, with S3 locking. One state file per config, and per environment for the app.
- **Permissions:** the AWS provider assumes `TerraformDeployRole` (`var.terraform_role_arn`), or the read-only `TerraformPlanRole` for pull request plans. Your own credentials and the GitHub roles never change resources directly.
- Both come from the workshop's bootstrap template (`terraform-bootstrap.yaml`). In the IDE, set once:

```bash
export TF_CLI_ARGS_init="-backend-config=bucket=commit-to-cloud-tfstate-<account>-<region>"
export TF_VAR_terraform_role_arn=arn:aws:iam::<account>:role/TerraformDeployRole
```

## Commands

```bash
terraform -chdir=infra/github-oidc init
terraform -chdir=infra/github-oidc apply -var-file=../settings.tfvars   # once, from your IDE
terraform -chdir=infra/app test                                         # offline, AWS mocked
```

First set your values in `infra/settings.tfvars` (see "Create your repository" in the workshop). The OIDC trust policies pin the numeric user and repository IDs that GitHub puts in the token's `sub` claim.

## Runners

Every job runs on an AWS CodeBuild-hosted runner:

```yaml
runs-on: codebuild-commit-to-cloud-runner-${{ github.run_id }}-${{ github.run_attempt }}
```

Create the runner once with `terraform -chdir=infra/runner apply -var-file=../settings.tfvars -var connection_arn=<GitHub connection ARN>`. The runner's own role can only write logs and use the connection: jobs get AWS permissions with OIDC.

## Security

This repository contains no credentials. GitHub stores only role ARNs and the Region, as Actions **variables**. The smoke-test token is generated with an ephemeral value and stored write-only, so it's never in the Terraform state.
Checked by Checkov on every pull request.
