resource "aws_instance" "discovery_stack" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.small"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.1.10"
  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]
  key_name               = aws_key_pair.kp.key_name

  user_data_base64 = base64encode(<<-EOF
    #!/bin/bash
    set -ex
    exec > >(tee /var/log/user-data.log)
    exec 2>&1
    
    # Swap
    fallocate -l 1G /swapfile; chmod 600 /swapfile; mkswap /swapfile; swapon /swapfile

    # Docker
    yum install -y docker; systemctl start docker; systemctl enable docker; usermod -aG docker ec2-user

    # Eureka Server
    # Puerto 8761
    docker run -d --name eureka-server --restart unless-stopped -p 8761:8761 \
      jpmorillom1/courthub-eureka-server:prod
    
    # Success log
    echo "Discovery Stack setup completed successfully at $(date)" >> /var/log/discovery-setup.log
    touch /var/log/user-data-complete
  EOF
  )
  tags = { Name = "CH-Discovery-Stack" }
}
