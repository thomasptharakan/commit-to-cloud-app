# Lets GitHub Actions in ONE repository get short-lived AWS credentials. No access keys anywhere.

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}
data "aws_region" "current" {}

locals {
  account   = data.aws_caller_identity.current.account_id
  partition = data.aws_partition.current.partition

  # Your repository, from settings.tfvars.
  github = {
    org     = var.github_org
    user_id = var.github_user_id
    repo    = var.github_repo
    repo_id = var.github_repo_id
  }

  # Created by the workshop (static/cfn/terraform-bootstrap.yaml).
  deploy_role_arn  = "arn:${local.partition}:iam::${local.account}:role/TerraformDeployRole"
  plan_role_arn    = "arn:${local.partition}:iam::${local.account}:role/TerraformPlanRole"
  state_bucket_arn = "arn:${local.partition}:s3:::commit-to-cloud-tfstate-${local.account}-${data.aws_region.current.region}"
}

# 1. Tell IAM to trust tokens issued by GitHub Actions.
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.existing_oidc_provider_arn == null ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  oidc_provider_arn = coalesce(var.existing_oidc_provider_arn, try(aws_iam_openid_connect_provider.github[0].arn, null))
}

# 2. The role your workflows on the main branch assume.
#
# 🎯 CHALLENGE (Module 2): this trust policy accepts a token from ANY branch,
#    tag or pull request in your repository. Lock it down to the main branch only.
module "github_actions_role" {
  source            = "../modules/github-oidc-role"
  name              = "GitHubActionsRole"
  description       = "Assumed by GitHub Actions in ${var.github_org}/${var.github_repo}"
  oidc_provider_arn = local.oidc_provider_arn
  github            = local.github
  subjects          = ["*"]
}

# The role can't change anything itself. It can only use the app's Terraform state
# and assume TerraformDeployRole, which makes the changes.
resource "aws_iam_role_policy" "github_actions_role" {
  name = "DeployWithTerraform"
  role = module.github_actions_role.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "AssumeTerraformDeployRole", Effect = "Allow", Action = "sts:AssumeRole", Resource = local.deploy_role_arn },
      { Sid = "ListAppState", Effect = "Allow", Action = "s3:ListBucket", Resource = local.state_bucket_arn,
      Condition = { StringLike = { "s3:prefix" = ["app/*", "env:/*"] } } },
      { Sid = "UseAppState", Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${local.state_bucket_arn}/app/*" },
    ]
  })
}

# 3. A read-only role for pull requests: it can run `terraform plan` but cannot deploy.
module "pull_request_role" {
  source            = "../modules/github-oidc-role"
  name              = "GitHubPullRequestRole"
  description       = "Read-only role for pull requests in ${var.github_org}/${var.github_repo}"
  oidc_provider_arn = local.oidc_provider_arn
  github            = local.github
  subjects          = ["pull_request"]
}

# It can read the dev state, but not write it, and assume the read-only TerraformPlanRole.
resource "aws_iam_role_policy" "pull_request_role" {
  name = "PlanWithTerraform"
  role = module.pull_request_role.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "AssumeTerraformPlanRole", Effect = "Allow", Action = "sts:AssumeRole", Resource = local.plan_role_arn },
      { Sid = "ListDevState", Effect = "Allow", Action = "s3:ListBucket", Resource = local.state_bucket_arn,
      Condition = { StringLike = { "s3:prefix" = ["app/dev/*", "env:/*"] } } },
      { Sid = "ReadDevState", Effect = "Allow", Action = "s3:GetObject", Resource = "${local.state_bucket_arn}/app/dev/terraform.tfstate" },
    ]
  })
}

output "github_actions_role_arn" {
  value = module.github_actions_role.arn
}

output "github_pull_request_role_arn" {
  value = module.pull_request_role.arn
}

# 4. One deploy role per environment. Each trusts only its GitHub environment and can use only that environment's state.
module "github_deploy_role" {
  for_each          = toset(["dev", "prod"])
  source            = "../modules/github-oidc-role"
  name              = "GitHubDeploy-${each.key}"
  description       = "Deploys the ${each.key} environment from ${var.github_org}/${var.github_repo}"
  oidc_provider_arn = local.oidc_provider_arn
  github            = local.github
  subjects          = ["environment:${each.key}"]
}

resource "aws_iam_role_policy" "github_deploy_role" {
  for_each = module.github_deploy_role
  name     = "DeployWithTerraform"
  role     = each.value.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "AssumeTerraformDeployRole", Effect = "Allow", Action = "sts:AssumeRole", Resource = local.deploy_role_arn },
      { Sid = "ListEnvState", Effect = "Allow", Action = "s3:ListBucket", Resource = local.state_bucket_arn,
      Condition = { StringLike = { "s3:prefix" = ["app/${each.key}/*"] } } },
      { Sid = "UseEnvState", Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${local.state_bucket_arn}/app/${each.key}/*" },
      # Secrets Manager appends a random suffix to the secret ARN, hence the "-*".
      { Sid = "ReadSmokeToken", Effect = "Allow", Action = "secretsmanager:GetSecretValue",
      Resource = "arn:${local.partition}:secretsmanager:${data.aws_region.current.region}:${local.account}:secret:commit-to-cloud/${each.key}/smoke-token-*" },
    ]
  })
}

output "github_deploy_role_arns" {
  description = "Environment name => ARN of its GitHubDeploy role."
  value       = { for env, m in module.github_deploy_role : env => m.arn }
}
