output "bastion_ip" {
  value       = aws_eip.bastion_eip.public_ip
  description = "Bastion Public Elastic IP"
}

output "elb_dns_name" {
  value       = aws_elb.api_gateway_elb.dns_name
  description = "Elastic Load Balancer Public DNS"
}

output "monitoring_ip" {
  value       = aws_instance.monitoring.public_ip
  description = "Monitoring Public IP (Grafana:3000)"
}

output "frontend_ip" {
  value       = aws_eip.frontend_eip.public_ip
  description = "Frontend Public Elastic IP"
}

output "discovery_private_ip" {
  value       = aws_instance.discovery_stack.private_ip
  description = "Eureka Server Fixed Private IP (172.31.29.34)"
}

output "db_stack_private_ip" {
  value       = aws_instance.db_stack.private_ip
  description = "DB Stack Fixed Private IP (172.31.21.112)"
}

output "kafka_stack_private_ip" {
  value       = aws_instance.db_stack.private_ip
  description = "Kafka Private IP (172.31.21.112)"
}

output "monitoring_private_ip" {
  value       = aws_instance.monitoring.private_ip
  description = "Monitoring Fixed Private IP (172.31.20.149)"
}

output "debug_selected_subnet" {
  value = data.aws_subnets.default.ids[0]
}

# ============================================================================
# Fixed Private IPs of Microservices Stacks
# ============================================================================

output "identity_stack_private_ip" {
  value       = aws_instance.identity_stack.private_ip
  description = "Private IP fija del Identity Stack (172.31.22.95)"
}

output "core_stack_private_ip" {
  value       = aws_instance.core_stack.private_ip
  description = "Private IP fija del Core Stack (172.31.18.25)"
}

output "async_stack_private_ip" {
  value       = aws_instance.async_stack.private_ip
  description = "Private IP fija del Async Stack (172.31.26.221)"
}

output "frontend_private_ip" {
  value       = aws_instance.frontend.private_ip
  description = "Private IP fija del Frontend (172.31.31.89)"
}

