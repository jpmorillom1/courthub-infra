resource "aws_instance" "frontend" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.small"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.1.50"
  vpc_security_group_ids = [aws_security_group.frontend_sg.id]
  key_name               = aws_key_pair.kp.key_name

  # Wait for Gateway to be ready (optional, but good practice)
  depends_on = [aws_autoscaling_group.gateway_asg]

  user_data_base64 = base64encode(<<-EOF
    #!/bin/bash
    set -ex
    exec > >(tee /var/log/user-data.log)
    exec 2>&1
    
    # Docker
    yum install -y docker; systemctl start docker; systemctl enable docker; usermod -aG docker ec2-user

    # Promtail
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
            host: frontend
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

    # Frontend Container
    # Make sure to pass environment variables if the image supports them at runtime (Vite is usually build-time)
    # If the image is already built, these variables may have no effect unless the entrypoint processes them.
    # We assume the jpmorillom1/courthub-frontend image is ready or supports runtime config.
    docker run -d --name frontend --restart unless-stopped -p 80:80 \
      -e VITE_FIREBASE_API_KEY="${var.vite_firebase_api_key}" \
      -e VITE_FIREBASE_AUTH_DOMAIN="${var.vite_firebase_auth_domain}" \
      -e VITE_FIREBASE_PROJECT_ID="${var.vite_firebase_project_id}" \
      -e VITE_FIREBASE_STORAGE_BUCKET="${var.vite_firebase_storage_bucket}" \
      -e VITE_FIREBASE_MESSAGING_SENDER_ID="${var.vite_firebase_messaging_sender_id}" \
      -e VITE_FIREBASE_APP_ID="${var.vite_firebase_app_id}" \
      jpmorillom1/courthub-frontend:latest
    
    # Success log
    echo "Frontend setup completed successfully at $(date)" >> /var/log/frontend-setup.log
    touch /var/log/user-data-complete
  EOF
  )
  tags = { Name = "CH-Frontend" }
}
