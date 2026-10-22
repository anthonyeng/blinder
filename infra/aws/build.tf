# Container images: two ECR repositories, built in the cloud by CodeBuild (x86_64 - PaddleOCR has
# no Linux ARM build - so nothing is emulated on the Mac). scripts/aws/build.sh zips the committed
# code (`git archive`), uploads it to the build bucket and starts the build (buildspec.yml).

resource "aws_ecr_repository" "repo" {
  for_each = toset(["server", "dashboard"])

  name                 = "${var.name}-${each.key}"
  image_tag_mutability = "MUTABLE" # ":latest" moves; deployments use the commit tag
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }

  encryption_configuration {
    encryption_type = "AES256"
  }
}

resource "aws_ecr_lifecycle_policy" "repo" {
  for_each   = aws_ecr_repository.repo
  repository = each.value.name

  policy = jsonencode({
    rules = [{
      rulePriority = 1
      description  = "Keep the last 10 images"
      selection = {
        tagStatus   = "any"
        countType   = "imageCountMoreThan"
        countNumber = 10
      }
      action = { type = "expire" }
    }]
  })
}

# ------------------------------------------------------------------ build bucket (source zips)
resource "aws_s3_bucket" "build" {
  bucket        = "${var.name}-build-${local.account}-${var.region}"
  force_destroy = true
}

resource "aws_s3_bucket_public_access_block" "build" {
  bucket                  = aws_s3_bucket.build.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "build" {
  bucket = aws_s3_bucket.build.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "build" {
  bucket = aws_s3_bucket.build.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "build" {
  bucket = aws_s3_bucket.build.id

  rule {
    id     = "expire-source-zips"
    status = "Enabled"
    filter {}

    expiration {
      days = 7
    }
  }
}

resource "aws_s3_bucket_policy" "build" {
  bucket     = aws_s3_bucket.build.id
  policy     = data.aws_iam_policy_document.tls_only["build"].json
  depends_on = [aws_s3_bucket_public_access_block.build]
}

# ------------------------------------------------------------------ CodeBuild
resource "aws_cloudwatch_log_group" "build" {
  name              = "/${var.name}/codebuild"
  retention_in_days = var.log_retention_days
}

data "aws_iam_policy_document" "codebuild_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["codebuild.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "codebuild" {
  name               = "${var.name}-codebuild"
  assume_role_policy = data.aws_iam_policy_document.codebuild_assume.json
}

data "aws_iam_policy_document" "codebuild" {
  statement {
    sid       = "EcrLogin"
    actions   = ["ecr:GetAuthorizationToken"]
    resources = ["*"] # account-wide by design: there is no per-repository login
  }

  statement {
    sid = "EcrPush"
    actions = [
      "ecr:BatchCheckLayerAvailability",
      "ecr:BatchGetImage",
      "ecr:CompleteLayerUpload",
      "ecr:GetDownloadUrlForLayer",
      "ecr:InitiateLayerUpload",
      "ecr:PutImage",
      "ecr:UploadLayerPart",
    ]
    resources = [for r in aws_ecr_repository.repo : r.arn]
  }

  statement {
    sid       = "ReadSource"
    actions   = ["s3:GetObject", "s3:GetObjectVersion"]
    resources = ["${aws_s3_bucket.build.arn}/*"]
  }

  statement {
    sid       = "ReadSourceBucket"
    actions   = ["s3:GetBucketLocation", "s3:ListBucket"]
    resources = [aws_s3_bucket.build.arn]
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.build.arn}:*"]
  }
}

resource "aws_iam_role_policy" "codebuild" {
  name   = "build-and-push"
  role   = aws_iam_role.codebuild.id
  policy = data.aws_iam_policy_document.codebuild.json
}

resource "aws_codebuild_project" "images" {
  name          = "${var.name}-images"
  description   = "Builds blinder-server (x86_64, models baked in) and blinder-dashboard, pushes them to ECR"
  service_role  = aws_iam_role.codebuild.arn
  build_timeout = 90 # minutes: PyTorch, PaddleOCR and ~2 GB of model weights

  source {
    type      = "S3"
    location  = "${aws_s3_bucket.build.bucket}/source/latest.zip" # overridden per build by build.sh
    buildspec = "infra/aws/buildspec.yml"
  }

  artifacts {
    type = "NO_ARTIFACTS"
  }

  environment {
    type            = "LINUX_CONTAINER"
    compute_type    = "BUILD_GENERAL1_LARGE"
    image           = var.codebuild_image
    privileged_mode = true # docker build

    environment_variable {
      name  = "ACCOUNT_ID"
      value = local.account
    }
    environment_variable {
      name  = "SERVER_REPO"
      value = aws_ecr_repository.repo["server"].repository_url
    }
    environment_variable {
      name  = "DASHBOARD_REPO"
      value = aws_ecr_repository.repo["dashboard"].repository_url
    }
    environment_variable {
      name  = "IMAGE_TAG"
      value = "latest" # build.sh passes the commit SHA
    }
  }

  logs_config {
    cloudwatch_logs {
      group_name = aws_cloudwatch_log_group.build.name
    }
  }
}
