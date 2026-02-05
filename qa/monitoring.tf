resource "aws_instance" "monitoring" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.medium"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.20.149"
  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]
  key_name               = aws_key_pair.kp.key_name

  user_data_base64 = base64encode(<<-EOF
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

    # 3. Configure Promtail (Self-monitoring)
    # Note: Loki runs on this same machine on port 3100
    cat <<'PROMTAIL' > /etc/promtail-config.yaml
    server:
      http_listen_port: 9080
      grpc_listen_port: 0

    positions:
      filename: /tmp/positions.yaml

    clients:
      - url: http://localhost:3100/loki/api/v1/push

    scrape_configs:
      - job_name: system
        static_configs:
        - targets:
            - localhost
          labels:
            job: varlogs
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
      --network host \
      --restart unless-stopped \
      grafana/promtail:latest -config.file=/etc/promtail/config.yml

    # 4. Configure Loki, Prometheus, Grafana
    mkdir -p /opt/monitoring
    cd /opt/monitoring

    # Loki Config
    cat <<'LOKI' > loki-config.yaml
    auth_enabled: false
    server:
      http_listen_port: 3100
      grpc_listen_port: 9096
    common:
      instance_addr: 127.0.0.1
      path_prefix: /tmp/loki
      storage:
        filesystem:
          chunks_directory: /tmp/loki/chunks
          rules_directory: /tmp/loki/rules
      replication_factor: 1
      ring:
        kvstore:
          store: inmemory
    schema_config:
      configs:
        - from: 2020-10-24
          store: boltdb-shipper
          object_store: filesystem
          schema: v11
          index:
            prefix: index_
            period: 24h
    LOKI

    # Prometheus Config
    cat <<'PROM' > prometheus.yml
    global:
      scrape_interval: 15s
      evaluation_interval: 15s
    
    scrape_configs:
      # Automatic discovery from Eureka
      - job_name: 'courthub-services'
        metrics_path: '/actuator/prometheus'
        eureka_sd_configs:
          - server: http://${aws_instance.discovery_stack.private_ip}:8761/eureka
            refresh_interval: 30s
        relabel_configs:
          # Use application name as label
          - source_labels: [__meta_eureka_app_name]
            target_label: application
          # Use instance ID
          - source_labels: [__meta_eureka_app_instance_id]
            target_label: instance_id
          # Keep only UP instances
          - source_labels: [__meta_eureka_app_instance_status]
            regex: UP
            action: keep
    PROM
    
    # Docker Compose Monitoring
    cat <<'COMPOSE' > docker-compose.yml
    version: '3'
    services:
      loki:
        image: grafana/loki:2.9.0
        ports:
          - "3100:3100"
        command: -config.file=/etc/loki/local-config.yaml
        volumes:
          - ./loki-config.yaml:/etc/loki/local-config.yaml
        networks:
          - monitoring

      prometheus:
        image: prom/prometheus:latest
        ports:
          - "9090:9090"
        volumes:
          - ./prometheus.yml:/etc/prometheus/prometheus.yml
        networks:
          - monitoring

      grafana:
        image: grafana/grafana:latest
        ports:
          - "3000:3000"
        environment:
          - GF_Auth_ANONYMOUS_ENABLED=true
          - GF_AUTH_ANONYMOUS_ORG_ROLE=Admin
        networks:
          - monitoring
    
    networks:
      monitoring:
        driver: bridge
    COMPOSE

    # Install Compose and start
    curl -L "https://github.com/docker/compose/releases/download/v2.24.0/docker-compose-linux-x86_64" -o /usr/local/bin/docker-compose
    chmod +x /usr/local/bin/docker-compose
    
    # Wait for Docker to be ready
    sleep 5
    
    # Start monitoring services
    cd /opt/monitoring
    /usr/local/bin/docker-compose up -d
    
    # Success log
    echo "Monitoring setup completed successfully at $(date)" >> /var/log/monitoring-setup.log
    
    # Ensure instance doesn't shut down
    touch /var/log/user-data-complete
  EOF
  )

  tags = { Name = "CH-Monitoring" }
}
