# The serverless API: HTTP API -> Lambda -> DynamoDB, plus a secret the API checks on /admin/health.

locals {
  name = "commit-to-cloud-${var.env_name}"
}

resource "aws_dynamodb_table" "items" {
  #checkov:skip=CKV_AWS_119: DynamoDB encrypts every table at rest. A customer managed KMS key is out of scope for the workshop.
  name         = "${local.name}-items"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "id"
  point_in_time_recovery {
    enabled = true
  }

  attribute {
    name = "id"
    type = "S"
  }
}

# A random token, stored in Secrets Manager. The API checks it on /admin/health,
# and the pipeline reads it to run an authenticated smoke test (Module 5).
# The value is ephemeral and write-only: it never appears in the plan or the Terraform state.
ephemeral "random_password" "smoke_token" {
  length  = 32
  special = false
}

resource "aws_secretsmanager_secret" "smoke_token" {
  #checkov:skip=CKV_AWS_149: Encrypted with the AWS managed key for Secrets Manager. A customer managed key is out of scope.
  name                    = "commit-to-cloud/${var.env_name}/smoke-token"
  description             = "Token for the post-deployment smoke test"
  recovery_window_in_days = 0
}

resource "aws_secretsmanager_secret_version" "smoke_token" {
  secret_id                = aws_secretsmanager_secret.smoke_token.id
  secret_string_wo         = ephemeral.random_password.smoke_token.result
  secret_string_wo_version = 1
}

# The function's code: everything in lambda/api/.
data "archive_file" "api" {
  type        = "zip"
  source_dir  = "${path.module}/../../lambda/api"
  output_path = "${path.module}/.build/api.zip"
}

resource "aws_cloudwatch_log_group" "api" {
  #checkov:skip=CKV_AWS_158: The function logs no secrets. CloudWatch Logs encrypts logs at rest.
  name              = "/aws/lambda/${local.name}-api"
  retention_in_days = 365
}

resource "aws_iam_role" "api" {
  name = "${local.name}-api"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "lambda.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

# Only what the code calls: write its logs, Scan and PutItem on its table, and read its secret.
resource "aws_iam_role_policy" "api" {
  name = "ApiFunction"
  role = aws_iam_role.api.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Sid = "WriteLogs", Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents"], Resource = "${aws_cloudwatch_log_group.api.arn}:*" },
      { Sid = "UseItemsTable", Effect = "Allow", Action = ["dynamodb:Scan", "dynamodb:PutItem"], Resource = aws_dynamodb_table.items.arn },
      { Sid = "ReadSmokeToken", Effect = "Allow", Action = "secretsmanager:GetSecretValue", Resource = aws_secretsmanager_secret.smoke_token.arn },
    ]
  })
}

resource "aws_lambda_function" "api" {
  # Checkov (Module 6): platform findings we accept for this function, each with a reason.
  #checkov:skip=CKV_AWS_50: X-Ray tracing is out of scope for the workshop.
  #checkov:skip=CKV_AWS_115: No reserved concurrency: new accounts have a low concurrency limit to share.
  #checkov:skip=CKV_AWS_116: The API calls the function synchronously, so there are no failed events to keep.
  #checkov:skip=CKV_AWS_117: The function only calls AWS APIs, so it doesn't need to run in a VPC.
  #checkov:skip=CKV_AWS_173: The environment variables hold names and ARNs, not secrets. Lambda encrypts them at rest.
  #checkov:skip=CKV_AWS_272: Code signing is out of scope: the pipeline is the only way to deploy code.
  function_name    = "${local.name}-api"
  role             = aws_iam_role.api.arn
  runtime          = "nodejs24.x"
  architectures    = ["arm64"]
  handler          = "index.handler"
  filename         = data.archive_file.api.output_path
  source_code_hash = data.archive_file.api.output_base64sha256
  memory_size      = 256
  timeout          = 10

  environment {
    variables = {
      TABLE_NAME             = aws_dynamodb_table.items.name
      SMOKE_TOKEN_SECRET_ARN = aws_secretsmanager_secret.smoke_token.arn
      STAGE                  = var.env_name
      APP_VERSION            = var.app_version
    }
  }

  logging_config {
    log_format = "Text"
    log_group  = aws_cloudwatch_log_group.api.name
  }

  depends_on = [aws_iam_role_policy.api]
}

resource "aws_apigatewayv2_api" "http" {
  name          = local.name
  description   = "Commit to Cloud API (${var.env_name})"
  protocol_type = "HTTP"

  # The web page is created first, so the API can allow calls from its address only (CORS).
  cors_configuration {
    allow_origins = [local.website_origin]
    allow_methods = ["GET", "POST"]
    allow_headers = ["content-type"]
    max_age       = 3600
  }
}

resource "aws_apigatewayv2_integration" "api" {
  api_id                 = aws_apigatewayv2_api.http.id
  integration_type       = "AWS_PROXY"
  integration_uri        = aws_lambda_function.api.invoke_arn
  payload_format_version = "2.0"
}

resource "aws_apigatewayv2_route" "api" {
  for_each  = toset(["GET /", "GET /items", "POST /items", "GET /admin/health"])
  api_id    = aws_apigatewayv2_api.http.id
  route_key = each.value
  target    = "integrations/${aws_apigatewayv2_integration.api.id}"
}

# Log every request to CloudWatch Logs.
resource "aws_cloudwatch_log_group" "api_access" {
  #checkov:skip=CKV_AWS_158: Access logs hold no secrets. CloudWatch Logs encrypts logs at rest.
  name              = "/aws/apigateway/${local.name}-access"
  retention_in_days = 365
}

resource "aws_apigatewayv2_stage" "default" {
  api_id      = aws_apigatewayv2_api.http.id
  name        = "$default"
  auto_deploy = true

  access_log_settings {
    destination_arn = aws_cloudwatch_log_group.api_access.arn
    format = jsonencode({
      requestId      = "$context.requestId"
      ip             = "$context.identity.sourceIp"
      requestTime    = "$context.requestTime"
      httpMethod     = "$context.httpMethod"
      routeKey       = "$context.routeKey"
      status         = "$context.status"
      protocol       = "$context.protocol"
      responseLength = "$context.responseLength"
    })
  }
}

resource "aws_lambda_permission" "api" {
  statement_id  = "AllowHttpApi"
  action        = "lambda:InvokeFunction"
  function_name = aws_lambda_function.api.function_name
  principal     = "apigateway.amazonaws.com"
  source_arn    = "${aws_apigatewayv2_api.http.execution_arn}/*/*"
}
