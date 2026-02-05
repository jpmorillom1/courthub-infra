# ============================================================================
# ELASTIC IPs - Solo para recursos con acceso público directo
# ============================================================================

# Bastion (Jump Box) - Requiere IP pública para acceso SSH
resource "aws_eip" "bastion_eip" {
  instance = aws_instance.bastion.id
  tags = {
    Name = "CH-Bastion-EIP"
  }
}

# Frontend - Requiere IP pública para acceso web directo
resource "aws_eip" "frontend_eip" {
  instance = aws_instance.frontend.id
  tags = {
    Name = "CH-Frontend-EIP"
  }
}

