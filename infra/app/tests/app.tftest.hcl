# Checks the app without touching AWS: every AWS call is mocked.
# Run with: terraform test

mock_provider "aws" {
  override_data {
    target = data.aws_region.current
    values = { region = "eu-west-2" }
  }
  mock_resource "aws_iam_role" {
    defaults = { arn = "arn:aws:iam::111111111111:role/mock" }
  }
  mock_resource "aws_cloudwatch_log_group" {
    defaults = { arn = "arn:aws:logs:eu-west-2:111111111111:log-group:mock" }
  }
  mock_resource "aws_dynamodb_table" {
    defaults = { arn = "arn:aws:dynamodb:eu-west-2:111111111111:table/mock" }
  }
  mock_resource "aws_secretsmanager_secret" {
    defaults = { arn = "arn:aws:secretsmanager:eu-west-2:111111111111:secret:mock-AbCdEf" }
  }
  mock_resource "aws_s3_bucket" {
    defaults = { arn = "arn:aws:s3:::mock-website", bucket_regional_domain_name = "mock-website.s3.eu-west-2.amazonaws.com" }
  }
  mock_resource "aws_cloudfront_distribution" {
    defaults = { arn = "arn:aws:cloudfront::111111111111:distribution/MOCK", domain_name = "d111111abcdef8.cloudfront.net" }
  }
  mock_resource "aws_lambda_function" {
    defaults = { invoke_arn = "arn:aws:apigateway:eu-west-2:lambda:path/2015-03-31/functions/arn:aws:lambda:eu-west-2:111111111111:function:mock/invocations" }
  }
  mock_resource "aws_apigatewayv2_api" {
    defaults = { api_endpoint = "https://abc123defg.execute-api.eu-west-2.amazonaws.com", execution_arn = "arn:aws:execute-api:eu-west-2:111111111111:abc123defg" }
  }
}

variables {
  env_name           = "dev"
  app_version        = "abc123"
  terraform_role_arn = "arn:aws:iam::111111111111:role/TerraformDeployRole"
}

run "lambda_runs_on_nodejs_24_with_the_app_version_set" {
  assert {
    condition     = aws_lambda_function.api.runtime == "nodejs24.x"
    error_message = "The function must run on Node.js 24."
  }
  assert {
    condition     = aws_lambda_function.api.environment[0].variables.APP_VERSION == "abc123"
    error_message = "The function must know which commit is deployed."
  }
}

run "http_api_exposes_the_expected_routes" {
  assert {
    condition     = toset(keys(aws_apigatewayv2_route.api)) == toset(["GET /", "GET /items", "POST /items", "GET /admin/health"])
    error_message = "The API must have exactly the four app routes."
  }
}

run "smoke_test_token_lives_in_secrets_manager_not_in_code" {
  assert {
    condition     = aws_secretsmanager_secret.smoke_token.name == "commit-to-cloud/dev/smoke-token"
    error_message = "The token must be in Secrets Manager, under the environment's name."
  }
  assert {
    condition     = aws_secretsmanager_secret_version.smoke_token.secret_string == null
    error_message = "The token value must never be in the Terraform code or state."
  }
}

run "web_page_is_in_a_private_bucket_that_only_cloudfront_can_read" {
  assert {
    condition = alltrue([
      aws_s3_bucket_public_access_block.website.block_public_acls,
      aws_s3_bucket_public_access_block.website.block_public_policy,
      aws_s3_bucket_public_access_block.website.ignore_public_acls,
      aws_s3_bucket_public_access_block.website.restrict_public_buckets,
    ])
    error_message = "The website bucket must block all public access."
  }
  assert {
    condition     = jsondecode(aws_s3_bucket_policy.website.policy).Statement[0].Principal.Service == "cloudfront.amazonaws.com"
    error_message = "Only CloudFront may read the website bucket."
  }
}

run "api_allows_browser_calls_from_the_cloudfront_site_only" {
  assert {
    condition     = aws_apigatewayv2_api.http.cors_configuration[0].allow_origins == toset(["https://d111111abcdef8.cloudfront.net"])
    error_message = "CORS must only allow the environment's CloudFront address."
  }
}

# 🎯 Module 6 challenge: uncomment this test, then make it pass.
run "table_has_point_in_time_recovery_enabled" {
  assert {
    condition     = aws_dynamodb_table.items.point_in_time_recovery[0].enabled
    error_message = "The items table must have point-in-time recovery enabled."
  }
}
