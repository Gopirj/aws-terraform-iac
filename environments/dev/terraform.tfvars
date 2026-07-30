aws_region               = "us-east-1"
environment              = "dev"
vpc_cidr                 = "10.0.0.0/16"
public_subnet_cidrs      = ["10.0.1.0/24", "10.0.2.0/24"]
private_subnet_cidrs     = ["10.0.10.0/24", "10.0.11.0/24"]
availability_zones       = ["us-east-1a", "us-east-1b"]

ec2_instance_type        = "t3.micro"
ec2_min_size             = 1
ec2_max_size             = 2
ec2_desired_capacity     = 1
ec2_health_check_path    = "/health"

rds_engine               = "mysql"
rds_instance_class       = "db.t3.micro"
rds_allocated_storage    = 20
rds_max_allocated_storage = 50
rds_db_name              = "appdb_dev"
rds_master_username      = "admin"
rds_backup_retention_period = 3
rds_multi_az             = false
rds_deletion_protection  = false
rds_skip_final_snapshot  = true
