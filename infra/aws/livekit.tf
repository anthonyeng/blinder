# Live video: a self-hosted LiveKit server on EC2, so camera video never leaves the AWS account.
#
# An Auto Scaling Group of exactly one instance replaces it automatically if it fails. The Elastic
# IP below is attached by the instance itself at boot (user data), so a replacement keeps the same
# address and therefore the same free HTTPS name: live.<ip-with-dashes>.sslip.io (sslip.io turns
# that name back into the IP; Caddy gets a Let's Encrypt certificate for it).
# No SSH: administration goes through AWS Systems Manager (Session Manager).

resource "aws_eip" "livekit" {
  domain = "vpc"
  tags   = { Name = "${var.name}-livekit" }
}

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

data "aws_iam_policy_document" "ec2_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["ec2.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "livekit" {
  name               = "${var.name}-livekit-host"
  assume_role_policy = data.aws_iam_policy_document.ec2_assume.json
}

resource "aws_iam_role_policy_attachment" "livekit_ssm" {
  role       = aws_iam_role.livekit.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

data "aws_iam_policy_document" "livekit" {
  statement {
    sid     = "TakeTheFixedIp"
    actions = ["ec2:AssociateAddress"]
    resources = [
      "arn:aws:ec2:${var.region}:${local.account}:elastic-ip/${aws_eip.livekit.allocation_id}",
      "arn:aws:ec2:${var.region}:${local.account}:instance/*",
      "arn:aws:ec2:${var.region}:${local.account}:network-interface/*",
    ]
  }

  statement {
    sid       = "ReadTheLiveKitKeysOnly"
    actions   = ["secretsmanager:GetSecretValue"]
    resources = [aws_secretsmanager_secret.livekit.arn]
  }
}

resource "aws_iam_role_policy" "livekit" {
  name   = "livekit-host"
  role   = aws_iam_role.livekit.id
  policy = data.aws_iam_policy_document.livekit.json
}

resource "aws_iam_instance_profile" "livekit" {
  name = "${var.name}-livekit-host"
  role = aws_iam_role.livekit.name
}

resource "aws_launch_template" "livekit" {
  name_prefix            = "${var.name}-livekit-"
  image_id               = data.aws_ssm_parameter.al2023.insecure_value # a public AMI id, not a secret
  instance_type          = var.livekit_instance_type
  update_default_version = true

  iam_instance_profile {
    arn = aws_iam_instance_profile.livekit.arn
  }

  network_interfaces {
    associate_public_ip_address = true # a temporary public IP until the Elastic IP is attached
    security_groups             = [aws_security_group.livekit.id]
    delete_on_termination       = true
  }

  metadata_options {
    http_endpoint               = "enabled"
    http_tokens                 = "required" # IMDSv2 only
    http_put_response_hop_limit = 1
  }

  block_device_mappings {
    device_name = "/dev/xvda"
    ebs {
      volume_size           = 20
      volume_type           = "gp3"
      encrypted             = true
      delete_on_termination = true
    }
  }

  user_data = base64encode(templatefile("${path.module}/templates/livekit-user-data.sh.tftpl", {
    region            = var.region
    eip_allocation_id = aws_eip.livekit.allocation_id
    eip_public_ip     = aws_eip.livekit.public_ip
    livekit_secret_id = aws_secretsmanager_secret.livekit.arn
    livekit_host      = local.livekit_host
    livekit_image     = var.livekit_image
    caddy_image       = var.caddy_image
  }))

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "${var.name}-livekit", Role = "livekit" }
  }

  tag_specifications {
    resource_type = "volume"
    tags          = { Name = "${var.name}-livekit" }
  }
}

resource "aws_autoscaling_group" "livekit" {
  name                      = "${var.name}-livekit"
  min_size                  = var.paused ? 0 : 1
  max_size                  = 1
  desired_capacity          = var.paused ? 0 : 1
  vpc_zone_identifier       = aws_subnet.public[*].id
  health_check_type         = "EC2"
  health_check_grace_period = 300
  enabled_metrics           = ["GroupInServiceInstances", "GroupDesiredCapacity"]

  launch_template {
    id      = aws_launch_template.livekit.id
    version = aws_launch_template.livekit.latest_version
  }

  # A changed launch template (new LiveKit version, new user data) replaces the instance.
  instance_refresh {
    strategy = "Rolling"
    preferences {
      min_healthy_percentage = 0
    }
  }

  tag {
    key                 = "Name"
    value               = "${var.name}-livekit"
    propagate_at_launch = true
  }
}
