# ============================================================================
# LLAVES SSH
# ============================================================================
resource "tls_private_key" "pk" {
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "aws_key_pair" "kp" {
  key_name   = "courthub-key-final-v2" # Updated name to avoid conflict if cleaning up
  public_key = tls_private_key.pk.public_key_openssh
}

resource "local_file" "ssh_key" {
  filename        = "courthub-key.pem"
  content         = tls_private_key.pk.private_key_pem
  file_permission = "0400"
}

# ============================================================================
# SECURITY GROUPS
# ============================================================================

# 1. Bastion SG: SSH only from anywhere (or restricted if preferred)
resource "aws_security_group" "bastion_sg" {
  name        = "courthub-bastion-sg"
  description = "Allow external SSH to Bastion"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 2. Internal SG: Full internal communication + SSH from Bastion + Monitoring Ports
resource "aws_security_group" "courthub_internal_sg" {
  name        = "courthub-internal-sg"
  description = "Internal security group for microservices"
  vpc_id      = data.aws_vpc.default.id

  # Allow all traffic between instances in the same group
  ingress {
    from_port = 0
    to_port   = 0
    protocol  = "-1"
    self      = true
  }

  # SSH only from Bastion
  ingress {
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion_sg.id]
  }

  # SSH from GitHub Actions runners (for CI/CD deployment)
  # GitHub Actions IPs: https://api.github.com/meta
  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"] # Adjust this to your CI/CD IPs if you want more security
    description = "SSH for CI/CD"
  }

  # Allow access to API Gateway (9000) from ELB
  ingress {
    from_port       = 9000
    to_port         = 9000
    protocol        = "tcp"
    security_groups = [aws_security_group.elb_sg.id]
  }

  # Grafana - public access for monitoring
  ingress {
    from_port   = 3000
    to_port     = 3000
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 3. ELB SG: Public HTTP/HTTPS traffic
resource "aws_security_group" "elb_sg" {
  name        = "courthub-elb-sg"
  description = "Security Group for Public Elastic Load Balancer"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# 4. Frontend SG: Web traffic and SSH
resource "aws_security_group" "frontend_sg" {
  name        = "courthub-frontend-sg"
  description = "Security Group for Frontend"
  vpc_id      = data.aws_vpc.default.id

  ingress {
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]
  }

  ingress {
    from_port       = 22
    to_port         = 22
    protocol        = "tcp"
    security_groups = [aws_security_group.bastion_sg.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
