locals {
  engine_family = {
    mysql    = "mysql8.0"
    postgres = "postgres15"
  }
  family = var.engine == "postgres" ? "postgres15" : "mysql8.0"
}

resource "aws_db_subnet_group" "main" {
  name        = "db-subnet-group-${var.environment}"
  description = "Database subnet group for ${var.environment}"
  subnet_ids  = var.private_subnet_ids

  tags = {
    Name        = "db-subnet-group-${var.environment}"
    Environment = var.environment
  }
}

resource "aws_db_parameter_group" "main" {
  name        = "db-param-group-${var.environment}"
  family      = local.family
  description = "Parameter group for ${var.environment}"

  dynamic "parameter" {
    for_each = var.parameters
    content {
      name  = parameter.value.name
      value = parameter.value.value
    }
  }

  tags = {
    Name        = "db-param-group-${var.environment}"
    Environment = var.environment
  }
}

resource "aws_db_instance" "main" {
  identifier = "db-${var.environment}"

  engine         = var.engine
  engine_version = var.engine_version != null ? var.engine_version : var.engine == "postgres" ? "15.4" : "8.0.35"
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = var.storage_type
  storage_encrypted     = true

  db_name        = var.db_name
  username       = var.master_username
  password       = var.master_password
  port           = var.engine == "postgres" ? 5432 : 3306

  db_subnet_group_name   = aws_db_subnet_group.main.name
  parameter_group_name   = aws_db_parameter_group.main.name
  vpc_security_group_ids = [var.security_group_id]

  backup_retention_period = var.backup_retention_period
  backup_window           = var.backup_window
  maintenance_window      = var.maintenance_window

  multi_az               = var.multi_az
  deletion_protection    = var.deletion_protection
  skip_final_snapshot    = var.skip_final_snapshot

  copy_tags_to_snapshot = true

  tags = {
    Name        = "db-${var.environment}"
    Environment = var.environment
  }
}
