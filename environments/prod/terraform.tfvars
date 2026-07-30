aws_region                = "us-east-1"
environment               = "prod"
vpc_cidr                  = "10.2.0.0/16"
public_subnet_cidrs       = ["10.2.1.0/24", "10.2.2.0/24", "10.2.3.0/24"]
private_subnet_cidrs      = ["10.2.10.0/24", "10.2.11.0/24", "10.2.12.0/24"]
availability_zones        = ["us-east-1a", "us-east-1b", "us-east-1c"]

ec2_instance_type         = "t3.medium"
ec2_min_size              = 3
ec2_max_size              = 10
ec2_desired_capacity      = 3
ec2_health_check_path     = "/health"

rds_engine                = "mysql"
rds_instance_class        = "db.t3.large"
rds_allocated_storage     = 100
rds_max_allocated_storage = 500
rds_db_name               = "appdb_prod"
rds_master_username       = "admin"
rds_backup_retention_period = 30
rds_multi_az              = true
rds_deletion_protection   = true
rds_skip_final_snapshot   = false
