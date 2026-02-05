# ============================================================================
# 1. IDENTITY SEGMENT (Auth, User)
# ============================================================================
resource "aws_instance" "identity_stack" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.medium"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.1.30"
  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]
  key_name               = aws_key_pair.kp.key_name

  depends_on = [aws_instance.db_stack]

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -ex
    exec > >(tee /var/log/user-data.log)
    exec 2>&1
    
    # Swap
    fallocate -l 1G /swapfile
    chmod 600 /swapfile
    mkswap /swapfile
    swapon /swapfile

    # Docker
    yum install -y docker
    systemctl start docker
    systemctl enable docker
    usermod -aG docker ec2-user

    # Docker Compose
    curl -L "https://github.com/docker/compose/releases/download/v2.24.0/docker-compose-linux-x86_64" -o /usr/local/bin/docker-compose
    chmod +x /usr/local/bin/docker-compose    
    # Instalar netcat para verificar puertos
    yum install -y nc

    # 3. Get host private IP for Eureka
    TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
    export HOST_IP=$(curl -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
    echo "Host IP detected: $HOST_IP"

    # 4. Promtail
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
            host: identity-stack
            service: system
            __path__: /var/log/*
      - job_name: docker-containers
        static_configs:
        - targets: [localhost]
          labels:
            job: docker
            host: identity-stack
            __path__: /var/lib/docker/containers/*/*-json.log
        pipeline_stages:
          - json:
              expressions:
                output: log
                timestamp: time
          - timestamp:
              source: timestamp
              format: RFC3339Nano
          - regex:
              expression: "(?P<level>TRACE|DEBUG|INFO|WARN|ERROR|FATAL)"
              source: output
          - labels:
              level:
              service:
          - output:
              source: output
    PROMTAIL

    docker run -d --name promtail \
      -v /var/log:/var/log \
      -v /var/lib/docker/containers:/var/lib/docker/containers:ro \
      -v /etc/promtail-config.yaml:/etc/promtail/config.yml \
      --restart unless-stopped \
      grafana/promtail:latest -config.file=/etc/promtail/config.yml

    # App Stack
    mkdir -p /opt/courthub
    cd /opt/courthub

    cat <<'COMPOSE' > docker-compose.yml
    version: '3.8'
    services:
      user-service:
        image: jpmorillom1/courthub-user-service:prod
        container_name: courthub-user-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8081:8081"]
        environment:
          SPRING_DATASOURCE_URL: jdbc:postgresql://${aws_instance.db_stack.private_ip}:5432/courthub_user
          SPRING_DATASOURCE_USERNAME: ${var.db_username}
          SPRING_DATASOURCE_PASSWORD: ${var.db_password}
          JWT_SECRET: ${var.jwt_secret}
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.30"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M

      auth-service:
        image: jpmorillom1/courthub-auth-service:prod
        container_name: courthub-auth-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8080:8080"]
        environment:
          SPRING_DATASOURCE_URL: jdbc:postgresql://${aws_instance.db_stack.private_ip}:5432/courthub_auth
          SPRING_DATASOURCE_USERNAME: ${var.db_username}
          SPRING_DATASOURCE_PASSWORD: ${var.db_password}
          USER_SERVICE_URL: http://user-service:8081
          JWT_SECRET: ${var.jwt_secret}
          GOOGLE_CLIENT_ID: ${var.google_client_id}
          GOOGLE_CLIENT_SECRET: ${var.google_client_secret}
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.30"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M
    COMPOSE

    # Wait for Docker to be ready
    sleep 5
    
    # Wait for databases to be available
    echo "⏳ Waiting for PostgreSQL to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.db_stack.private_ip} 5432 >/dev/null 2>&1; then
        echo "✓ PostgreSQL disponible"
        break
      fi
      echo "  Intento $i/60..."
      sleep 5
    done

    echo "⏳ Esperando a que Kafka esté disponible..."
    for i in {1..60}; do
      if nc -z ${aws_instance.db_stack.private_ip} 9092 >/dev/null 2>&1; then
        echo "✓ Kafka disponible"
        break
      fi
      echo "  Intento $i/60..."
      sleep 5
    done

    echo "⏳ Esperando a que Eureka esté disponible..."
    for i in {1..60}; do
      if nc -z ${aws_instance.discovery_stack.private_ip} 8761 >/dev/null 2>&1; then
        echo "✓ Eureka disponible"
        break
      fi
      echo "  Intento $i/60..."
      sleep 5
    done
    
    # Start services
    /usr/local/bin/docker-compose up -d
    
    # Success log
    echo "Identity Stack setup completed successfully at $(date)" >> /var/log/identity-setup.log
    touch /var/log/user-data-complete
  EOF
  )
  tags = { Name = "CH-Identity-Stack" }
}

# ============================================================================
# 2. CORE LOGIC SEGMENT (Booking, Court, Payment)
# ============================================================================
resource "aws_instance" "core_stack" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.medium"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.1.40"
  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]
  key_name               = aws_key_pair.kp.key_name

  depends_on = [aws_instance.db_stack]

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -e
    fallocate -l 1G /swapfile; chmod 600 /swapfile; mkswap /swapfile; swapon /swapfile
    yum install -y docker nc; systemctl start docker; systemctl enable docker; usermod -aG docker ec2-user
    curl -L "https://github.com/docker/compose/releases/latest/download/docker-compose-$(uname -s)-$(uname -m)" -o /usr/local/bin/docker-compose; chmod +x /usr/local/bin/docker-compose

    # Obtener IP privada del host para Eureka
    TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
    export HOST_IP=$(curl -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
    echo "Host IP detected: $HOST_IP"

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
            host: core-stack
            service: system
            __path__: /var/log/*
      - job_name: docker-containers
        static_configs:
        - targets: [localhost]
          labels:
            job: docker
            host: core-stack
            __path__: /var/lib/docker/containers/*/*-json.log
        pipeline_stages:
          - json:
              expressions:
                output: log
                timestamp: time
          - timestamp:
              source: timestamp
              format: RFC3339Nano
          - regex:
              expression: "(?P<level>TRACE|DEBUG|INFO|WARN|ERROR|FATAL)"
              source: output
          - labels:
              level:
              service:
          - output:
              source: output
    PROMTAIL
    docker run -d --name promtail \
      -v /var/log:/var/log \
      -v /var/lib/docker/containers:/var/lib/docker/containers:ro \
      -v /var/log:/var/log \
      -v /etc/promtail-config.yaml:/etc/promtail/config.yml \
      --restart unless-stopped \
      grafana/promtail:latest -config.file=/etc/promtail/config.yml

    # App Stack
    mkdir -p /opt/courthub; cd /opt/courthub

    cat <<'COMPOSE' > docker-compose.yml
    version: '3.8'
    services:
      court-service:
        image: jpmorillom1/courthub-court-service:prod
        container_name: courthub-court-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8082:8082"]
        environment:
          SPRING_DATASOURCE_URL: jdbc:postgresql://${aws_instance.db_stack.private_ip}:5432/courthub_court
          SPRING_DATASOURCE_USERNAME: ${var.db_username}
          SPRING_DATASOURCE_PASSWORD: ${var.db_password}
          KAFKA_BOOTSTRAP_SERVERS: ${aws_instance.db_stack.private_ip}:9092
          JWT_SECRET: ${var.jwt_secret}
          REDIS_HOST: ${aws_instance.db_stack.private_ip}
          REDIS_PORT: "6379"
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.40"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M

      booking-service:
        image: jpmorillom1/courthub-booking-service:prod
        container_name: courthub-booking-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8083:8083"]
        environment:
          SPRING_DATASOURCE_URL: jdbc:postgresql://${aws_instance.db_stack.private_ip}:5432/courthub_booking
          SPRING_DATASOURCE_USERNAME: ${var.db_username}
          SPRING_DATASOURCE_PASSWORD: ${var.db_password}
          KAFKA_BOOTSTRAP_SERVERS: ${aws_instance.db_stack.private_ip}:9092
          SLOT_DURATION_MINUTES: ${var.slot_duration_minutes}
          SLOT_GENERATION_DAYS_FORWARD: ${var.slot_generation_days_forward}
          JWT_SECRET: ${var.jwt_secret}
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.40"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M

      payment-service:
        image: jpmorillom1/courthub-payment-service:prod
        container_name: courthub-payment-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8086:8086"]
        environment:
          SPRING_DATASOURCE_URL: jdbc:postgresql://${aws_instance.db_stack.private_ip}:5432/courthub_payment
          SPRING_DATASOURCE_USERNAME: ${var.db_username}
          SPRING_DATASOURCE_PASSWORD: ${var.db_password}
          KAFKA_BOOTSTRAP_SERVERS: ${aws_instance.db_stack.private_ip}:9092
          STRIPE_API_KEY: ${var.stripe_api_key}
          STRIPE_WEBHOOK_SECRET: ${var.stripe_webhook_secret}
          STRIPE_SUCCESS_URL: ${var.stripe_success_url}
          STRIPE_CANCEL_URL: ${var.stripe_cancel_url}
          STRIPE_PRICE_PER_HOUR: ${var.stripe_price_per_hour}
          JWT_SECRET: ${var.jwt_secret}
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.40"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M
    COMPOSE
    
    # Wait for Docker to be ready
    sleep 5
        # Wait for databases to be available
    echo "⏳ Waiting for PostgreSQL to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.db_stack.private_ip} 5432 >/dev/null 2>&1; then
        echo "✓ PostgreSQL available"
        break
      fi
      echo "  Attempt $i/60..."
      sleep 5
    done

    echo "⏳ Waiting for Kafka to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.db_stack.private_ip} 9092 >/dev/null 2>&1; then
        echo "✓ Kafka available"
        break
      fi
      echo "  Attempt $i/60..."
      sleep 5
    done

    echo "⏳ Waiting for Eureka to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.discovery_stack.private_ip} 8761 >/dev/null 2>&1; then
        echo "✓ Eureka available"
        break
      fi
      echo "  Attempt $i/60..."
      sleep 5
    done
        # Start services
    /usr/local/bin/docker-compose up -d
    
    # Success log
    echo "Core Stack setup completed successfully at $(date)" >> /var/log/core-setup.log
    touch /var/log/user-data-complete
  EOF
  )
  tags = { Name = "CH-Core-Stack" }
}

# ============================================================================
# 3. ASYNC & ANALYTICS SEGMENT (Notification, Realtime, Analytics)
# ============================================================================
resource "aws_instance" "async_stack" {
  ami                    = data.aws_ami.amazon_linux_2023.id
  instance_type          = "t3.medium"
  subnet_id              = data.aws_subnets.default.ids[0]
  private_ip             = "172.31.1.45"
  vpc_security_group_ids = [aws_security_group.courthub_internal_sg.id]
  key_name               = aws_key_pair.kp.key_name

  depends_on = [aws_instance.db_stack, aws_instance.identity_stack]
  # Dependency on Identity because Notification calls User Service

  user_data = base64encode(<<-EOF
    #!/bin/bash
    set -e
    fallocate -l 1G /swapfile; chmod 600 /swapfile; mkswap /swapfile; swapon /swapfile
    yum install -y docker nc; systemctl start docker; systemctl enable docker; usermod -aG docker ec2-user
    curl -L "https://github.com/docker/compose/releases/download/v2.24.0/docker-compose-linux-x86_64" -o /usr/local/bin/docker-compose; chmod +x /usr/local/bin/docker-compose

    # Get host private IP for Eureka
    TOKEN=$(curl -X PUT "http://169.254.169.254/latest/api/token" -H "X-aws-ec2-metadata-token-ttl-seconds: 21600")
    export HOST_IP=$(curl -H "X-aws-ec2-metadata-token: $TOKEN" http://169.254.169.254/latest/meta-data/local-ipv4)
    echo "Host IP detected: $HOST_IP"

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
            host: async-stack
            service: system
            __path__: /var/log/*
      - job_name: docker-containers
        static_configs:
        - targets: [localhost]
          labels:
            job: docker
            host: async-stack
            __path__: /var/lib/docker/containers/*/*-json.log
        pipeline_stages:
          - json:
              expressions:
                output: log
                timestamp: time
          - timestamp:
              source: timestamp
              format: RFC3339Nano
          - regex:
              expression: "(?P<level>TRACE|DEBUG|INFO|WARN|ERROR|FATAL)"
              source: output
          - labels:
              level:
              service:
          - output:
              source: output
    PROMTAIL
    docker run -d --name promtail \
      -v /var/log:/var/log \
      -v /var/lib/docker/containers:/var/lib/docker/containers:ro \
      -v /etc/promtail-config.yaml:/etc/promtail/config.yml \
      --restart unless-stopped \
      grafana/promtail:latest -config.file=/etc/promtail/config.yml

    # App Stack
    mkdir -p /opt/courthub; cd /opt/courthub

    cat <<'COMPOSE' > docker-compose.yml
    version: '3.8'
    services:
      notification-service:
        image: jpmorillom1/courthub-notification-service:prod
        container_name: courthub-notification-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8084:8084"]
        environment:
          MONGODB_URI: mongodb://${aws_instance.db_stack.private_ip}:27017/courthub_notification
          KAFKA_BOOTSTRAP_SERVERS: ${aws_instance.db_stack.private_ip}:9092
          JWT_SECRET: ${var.jwt_secret}
          USER_SERVICE_URL: http://${aws_instance.identity_stack.private_ip}:8081
          MAIL_HOST: ${var.mail_host}
          MAIL_PORT: ${var.mail_port}
          MAIL_USERNAME: ${var.mail_username}
          MAIL_PASSWORD: ${var.mail_password}
          HIVEMQ_BROKER_URL: ${var.hivemq_broker_url}
          HIVEMQ_USERNAME: ${var.hivemq_username}
          HIVEMQ_PASSWORD: ${var.hivemq_password}
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M

      realtime-adapter:
        image: jpmorillom1/courthub-realtime-adapter-service:prod
        container_name: courthub-realtime-adapter
        restart: unless-stopped
        network_mode: "host"
        ports: ["8085:8085"]
        environment:
          KAFKA_BOOTSTRAP_SERVERS: ${aws_instance.db_stack.private_ip}:9092
          FIREBASE_DATABASE_URL: ${var.firebase_database_url}
          FIREBASE_CREDENTIALS_PATH: ${var.firebase_credentials_path}
          HIVEMQ_BROKER_URL: ${var.hivemq_broker_url}
          HIVEMQ_USERNAME: ${var.hivemq_username}
          HIVEMQ_PASSWORD: ${var.hivemq_password}
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.45"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M
      
      analytics-service:
        image: jpmorillom1/courthub-analytics-service:prod
        container_name: courthub-analytics-service
        restart: unless-stopped
        network_mode: "host"
        ports: ["8087:8087"] # Assuming 8087 if not defined, or adjusting if necessary.
        # In the original main.tf port list, analytics wasn't listed, but the image exists.
        environment:
          KAFKA_BOOTSTRAP_SERVERS: ${aws_instance.db_stack.private_ip}:9092
          MONGODB_URI: mongodb://${aws_instance.db_stack.private_ip}:27017/courthub_analytics
          BOOKING_SERVICE_URL: http://${aws_instance.core_stack.private_ip}:8083 # Assuming direct, or can use Eureka
          COURT_SERVICE_URL: http://${aws_instance.core_stack.private_ip}:8082
          USER_SERVICE_URL: http://${aws_instance.identity_stack.private_ip}:8081
          EUREKA_CLIENT_SERVICEURL_DEFAULTZONE: http://${aws_instance.discovery_stack.private_ip}:8761/eureka/
          EUREKA_INSTANCE_PREFER_IP_ADDRESS: "true"
          EUREKA_INSTANCE_IP_ADDRESS: "172.31.1.45"
          JAVA_OPTS: "-Xmx300m"
        deploy:
          resources:
            limits:
              memory: 400M
    COMPOSE
    
    # Wait for Docker to be ready
    sleep 5
        # Wait for databases to be available
    echo "⏳ Waiting for PostgreSQL to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.db_stack.private_ip} 5432 >/dev/null 2>&1; then
        echo "✓ PostgreSQL available"
        break
      fi
      echo "  Attempt $i/60..."
      sleep 5
    done

    echo "⏳ Waiting for Kafka to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.db_stack.private_ip} 9092 >/dev/null 2>&1; then
        echo "✓ Kafka available"
        break
      fi
      echo "  Attempt $i/60..."
      sleep 5
    done

    echo "⏳ Waiting for Eureka to be available..."
    for i in {1..60}; do
      if nc -z ${aws_instance.discovery_stack.private_ip} 8761 >/dev/null 2>&1; then
        echo "✓ Eureka available"
        break
      fi
      echo "  Attempt $i/60..."
      sleep 5
    done
        # Start services
    /usr/local/bin/docker-compose up -d
    
    # Success log
    echo "Async Stack setup completed successfully at $(date)" >> /var/log/async-setup.log
    touch /var/log/user-data-complete
  EOF
  )
  tags = { Name = "CH-Async-Stack" }
}
