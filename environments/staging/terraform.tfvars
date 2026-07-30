aws_region                = "us-east-1"
environment               = "staging"
vpc_cidr                  = "10.1.0.0/16"
public_subnet_cidrs       = ["10.1.1.0/24", "10.1.2.0/24"]
private_subnet_cidrs      = ["10.1.10.0/24", "10.1.11.0/24"]
availability_zones        = ["us-east-1a", "us-east-1b"]

ec2_instance_type         = "t3.small"
ec2_min_size              = 2
ec2_max_size              = 4
ec2_desired_capacity      = 2
ec2_health_check_path     = "/health"

rds_engine                = "mysql"
rds_instance_class        = "db.t3.small"
rds_allocated_storage     = 50
rds_max_allocated_storage = 150
rds_db_name               = "appdb_staging"
rds_master_username       = "admin"
rds_backup_retention_period = 7
rds_multi_az              = false
rds_deletion_protection   = false
rds_skip_final_snapshot   = false
