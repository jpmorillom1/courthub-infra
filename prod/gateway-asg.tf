# ============================================================================
# LAUNCH TEMPLATE PARA API GATEWAY (t3.small)
# ============================================================================
resource "aws_launch_template" "api_gateway_lt" {
  name_prefix   = "courthub-gateway-lt-"
  image_id      = data.aws_ami.amazon_linux_2023.id
  instance_type = "t3.small"
  key_name      = aws_key_pair.kp.key_name

  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -ex
    exec > >(tee /var/log/user-data.log)
    exec 2>&1
    
    # 1. Swap 1GB
    fallocate -l 1G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile
    echo '/swapfile none swap sw 0 0' | tee -a /etc/fstab

    # 2. Docker
    yum install -y docker
    systemctl start docker
    systemctl enable docker
    usermod -aG docker ec2-user

    # 3. Promtail
    cat <<'PROMTAIL' > /etc/promtail-config.yaml
    server:
      http_listen_port: 9080
      grpc_listen_port: 0
    positions:
      filename: /tmp/positions.yaml
    clients:
      - url: http://${aws_instance.monitoring.private_ip}:3100/loki/api/v1/push
    scrape_configs:
      - job_name: system
        static_configs:
        - targets: [localhost]
          labels:
            job: varlogs
            host: api-gateway
            __path__: /var/log/*
      - job_name: docker
        docker_sd_configs:
          - host: unix:///var/run/docker.sock
            refresh_interval: 5s
        relabel_configs:
          - source_labels: ['__meta_docker_container_name']
            regex: '/(.*)'
            target_label: 'container'
    PROMTAIL

    docker run -d --name promtail \
      -v /var/run/docker.sock:/var/run/docker.sock \
      -v /var/log:/var/log \
      -v /etc/promtail-config.yaml:/etc/promtail/config.yml \
      --restart unless-stopped \
      grafana/promtail:latest -config.file=/etc/promtail/config.yml

    # 3. Get host private IP for Eureka
    TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
    HOST_IP=$(curl -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
    echo "Host IP detected: $HOST_IP"

    # 4. API Gateway Container
    # Points to private IPs of segmented instances
    docker run -d --name api-gateway --restart unless-stopped --network host -p 9000:9000 \
      -e AUTH_SERVICE_URL=http://${aws_instance.identity_stack.private_ip}:8080 \
      -e USER_SERVICE_URL=http://${aws_instance.identity_stack.private_ip}:8081 \
      -e COURT_SERVICE_URL=http://${aws_instance.core_stack.private_ip}:8082 \
      -e BOOKING_SERVICE_URL=http://${aws_instance.core_stack.private_ip}:8083 \
      -e PAYMENT_SERVICE_URL=http://${aws_instance.core_stack.private_ip}:8086 \
      -e NOTIFICATION_SERVICE_URL=http://${aws_instance.async_stack.private_ip}:8084 \
      -e REALTIME_ADAPTER_SERVICE_URL=http://${aws_instance.async_stack.private_ip}:8085 \
      -e EUREKA_CLIENT_SERVICEURL_DEFAULTZONE=http://${aws_instance.discovery_stack.private_ip}:8761/eureka/ \
      -e EUREKA_INSTANCE_PREFER_IP_ADDRESS=true \
      -e EUREKA_INSTANCE_IP_ADDRESS=$HOST_IP \
      jpmorillom1/courthub-api-gateway:prod
    
    # Success log
    echo "API Gateway setup completed successfully at $(date)" >> /var/log/gateway-setup.log
    touch /var/log/user-data-complete
  EOF
  )

  tag_specifications {
    resource_type = "instance"
    tags          = { Name = "CH-API-Gateway" }
  }

  lifecycle {
    create_before_destroy = true
  }
}

# ============================================================================
# CLASSIC LOAD BALANCER (ELB)
# ============================================================================
resource "aws_elb" "api_gateway_elb" {
  name            = "courthub-gateway-elb"
  security_groups = [aws_security_group.elb_sg.id]
  subnets         = data.aws_subnets.default.ids

  listener {
    instance_port     = 9000
    instance_protocol = "http"
    lb_port           = 80
    lb_protocol       = "http"
  }

  health_check {
    healthy_threshold   = 2
    unhealthy_threshold = 2
    timeout             = 3
    target              = "HTTP:9000/actuator/health"
    interval            = 30
  }

  cross_zone_load_balancing   = true
  idle_timeout                = 400
  connection_draining         = true
  connection_draining_timeout = 400

  tags = {
    Name = "CH-Wrapper-ELB"
  }
}

# ============================================================================
# AUTO SCALING GROUP
# ============================================================================
resource "aws_autoscaling_group" "gateway_asg" {
  name                = "courthub-gateway-asg"
  vpc_zone_identifier = data.aws_subnets.default.ids

  # Use Classic ELB
  load_balancers            = [aws_elb.api_gateway_elb.name]
  health_check_type         = "ELB"
  health_check_grace_period = 300

  min_size         = 1
  max_size         = 3
  desired_capacity = 1

  launch_template {
    id      = aws_launch_template.api_gateway_lt.id
    version = "$Latest"
  }

  tag {
    key                 = "Name"
    value               = "CH-Gateway-ASG-Node"
    propagate_at_launch = true
  }

  lifecycle {
    create_before_destroy = true
  }

  # Ensure services are ready before starting Gateway
  depends_on = [
    aws_instance.identity_stack,
    aws_instance.core_stack,
    aws_instance.async_stack
  ]
}
