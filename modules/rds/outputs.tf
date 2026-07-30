output "db_instance_id" {
  value = aws_db_instance.main.id
}

output "db_endpoint" {
  value = aws_db_instance.main.endpoint
}

output "db_port" {
  value = aws_db_instance.main.port
}

output "db_name" {
  value = aws_db_instance.main.db_name
}

output "db_master_username" {
  value = aws_db_instance.main.username
}

output "db_subnet_group_name" {
  value = aws_db_subnet_group.main.name
}
