output "vpn_admin_url" {
  description = "Open this in a browser to reach the Pritunl admin UI."
  value       = "https://${aws_eip.vpn.public_ip}"
}

output "vpn_public_ip" {
  description = "Static public IP of the Pritunl VPN server. VPN clients connect to this address."
  value       = aws_eip.vpn.public_ip
}

output "vpn_instance_id" {
  description = "EC2 instance ID. Use with: aws ssm start-session --target <id>"
  value       = aws_instance.vpn.id
}

output "bootstrap_secret_name" {
  description = "Read the auto-generated admin username/password and setup token with: aws secretsmanager get-secret-value --secret-id <name> --query SecretString --output text"
  value       = aws_secretsmanager_secret.bootstrap.name
}

output "fetch_credentials_command" {
  description = "Copy/paste this once apply finishes (wait ~5 min for user_data) to print the Pritunl admin login."
  value       = "aws secretsmanager get-secret-value --region ${var.region} --secret-id ${aws_secretsmanager_secret.bootstrap.name} --query SecretString --output text | jq ."
}

output "ssm_connect_command" {
  description = "SSH-less shell into the VPN VM."
  value       = "aws ssm start-session --region ${var.region} --target ${aws_instance.vpn.id}"
}

output "tail_bootstrap_log_command" {
  description = "Watch the install script as it runs (run inside an SSM session)."
  value       = "sudo tail -f /var/log/pritunl-bootstrap.log"
}

output "vpc_cidr" {
  description = "VPC CIDR. Configure this as a Pritunl server 'Route' so VPN clients can reach private resources."
  value       = aws_vpc.this.cidr_block
}

output "vpn_client_cidr" {
  description = "Configure this as the Pritunl server 'Virtual Network'."
  value       = var.vpn_client_cidr
}

output "demo_target_private_ip" {
  description = "Private IP of the demo nginx target. Once VPN is up, hit http://<this-ip>/ from your laptop."
  value       = var.create_demo_target ? aws_instance.target[0].private_ip : null
}

output "cloudwatch_log_group" {
  description = "CloudWatch Logs group for Pritunl + bootstrap + syslog."
  value       = aws_cloudwatch_log_group.vpn.name
}
