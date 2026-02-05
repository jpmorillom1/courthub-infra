resource "aws_instance" "db_stack" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.medium"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.21.112"
  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]
  key_name               = aws_key_pair.kp.key_name

  # Using instance.private_ip for logging to Monitoring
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

    # 3. Configure Promtail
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
        - targets:
            - localhost
          labels:
            job: varlogs
            host: db-stack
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

    # 4. Start Databases
    mkdir -p /opt/init
    cat <<'SQL' > /opt/init/init.sql
    CREATE DATABASE courthub_user;
    CREATE DATABASE courthub_auth;
    CREATE DATABASE courthub_court;
    CREATE DATABASE courthub_booking;
    CREATE DATABASE courthub_payment;
    SQL
    
    # Postgres
    docker run -d --name postgres --restart unless-stopped -p 5432:5432 \
      -e POSTGRES_USER=${var.db_username} -e POSTGRES_PASSWORD=${var.db_password} \
      -v /opt/init/init.sql:/docker-entrypoint-initdb.d/init.sql postgres:16-alpine
    
    # MongoDB
    docker run -d --name mongodb --restart unless-stopped -p 27017:27017 mongo:7-jammy

    # Redis
    docker run -d --name redis --restart unless-stopped -p 6379:6379 redis:alpine

    # 5. Configure Kafka KRaft
    # Get Private IP (IMDSv2)
    TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
    PRIVATE_IP=$(curl -H "X-aws-ec2-metadata-token: $TOKEN" -s http://169.254.169.254/latest/meta-data/local-ipv4)

    docker run -d --name kafka --restart unless-stopped \
      -p 9092:9092 \
      -p 29093:29093 \
      -e KAFKA_CLUSTER_ID=MkU3OEVBNTcwNTJENDM2Qk \
      -e CLUSTER_ID=MkU3OEVBNTcwNTJENDM2Qk \
      -e KAFKA_PROCESS_ROLES=broker,controller \
      -e KAFKA_NODE_ID=1 \
      -e KAFKA_LISTENERS=PLAINTEXT://0.0.0.0:9092,CONTROLLER://0.0.0.0:29093 \
      -e KAFKA_ADVERTISED_LISTENERS=PLAINTEXT://$${PRIVATE_IP}:9092 \
      -e KAFKA_CONTROLLER_QUORUM_VOTERS=1@$${PRIVATE_IP}:29093 \
      -e KAFKA_CONTROLLER_LISTENER_NAMES=CONTROLLER \
      -e KAFKA_LISTENER_SECURITY_PROTOCOL_MAP=PLAINTEXT:PLAINTEXT,CONTROLLER:PLAINTEXT \
      -e KAFKA_OFFSETS_TOPIC_REPLICATION_FACTOR=1 \
      -e KAFKA_TRANSACTION_STATE_LOG_REPLICATION_FACTOR=1 \
      -e KAFKA_TRANSACTION_STATE_LOG_MIN_ISR=1 \
      confluentinc/cp-kafka:7.5.0

    # 6. Create Kafka Topics
    echo "⏳ Waiting for Kafka..."
    sleep 30

    TOPICS=(
      "booking.created"
      "booking.cancelled"
      "court.created"
      "court.updated"
      "court.status.changed"
      "court.schedule.updated"
      "payment.confirmed"
      "payment.failed"
    )

    for topic in "$${TOPICS[@]}"; do
      docker exec kafka kafka-topics \
        --bootstrap-server localhost:9092 \
        --create \
        --if-not-exists \
        --topic "$$topic" \
        --partitions 3 \
        --replication-factor 1 || true
    done
    
    # Log de éxito
    echo "DB + Kafka Stack setup completed successfully at $(date)" >> /var/log/db-kafka-setup.log
    touch /var/log/user-data-complete
  EOF
  )
  tags = { Name = "CH-DB-Kafka-Stack" }
}
