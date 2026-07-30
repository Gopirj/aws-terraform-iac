variable "aws_region" {
  description = "AWS region"
  type        = string
  default     = "us-east-1"
}

variable "environment" {
  description = "Environment name"
  type        = string
  default     = "prod"
}

variable "vpc_cidr" {
  description = "VPC CIDR block"
  type        = string
  default     = "10.2.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "Public subnet CIDRs"
  type        = list(string)
  default     = ["10.2.1.0/24", "10.2.2.0/24", "10.2.3.0/24"]
}

variable "private_subnet_cidrs" {
  description = "Private subnet CIDRs"
  type        = list(string)
  default     = ["10.2.10.0/24", "10.2.11.0/24", "10.2.12.0/24"]
}

variable "availability_zones" {
  description = "Availability zones"
  type        = list(string)
  default     = ["us-east-1a", "us-east-1b", "us-east-1c"]
}

variable "ec2_instance_type" {
  description = "EC2 instance type"
  type        = string
  default     = "t3.medium"
}

variable "ec2_min_size" {
  description = "ASG min size"
  type        = number
  default     = 3
}

variable "ec2_max_size" {
  description = "ASG max size"
  type        = number
  default     = 10
}

variable "ec2_desired_capacity" {
  description = "ASG desired capacity"
  type        = number
  default     = 3
}

variable "ec2_health_check_path" {
  description = "Health check path"
  type        = string
  default     = "/health"
}

variable "ec2_user_data" {
  description = "User data script"
  type        = string
  default     = null
}

variable "rds_engine" {
  description = "RDS engine"
  type        = string
  default     = "mysql"
}

variable "rds_engine_version" {
  description = "RDS engine version"
  type        = string
  default     = null
}

variable "rds_instance_class" {
  description = "RDS instance class"
  type        = string
  default     = "db.t3.large"
}

variable "rds_allocated_storage" {
  description = "RDS allocated storage"
  type        = number
  default     = 100
}

variable "rds_max_allocated_storage" {
  description = "RDS max allocated storage"
  type        = number
  default     = 500
}

variable "rds_db_name" {
  description = "Database name"
  type        = string
  default     = "appdb_prod"
}

variable "rds_master_username" {
  description = "Master username"
  type        = string
  default     = "admin"
}

variable "rds_master_password" {
  description = "Master password"
  type        = string
  sensitive   = true
}

variable "rds_backup_retention_period" {
  description = "Backup retention in days"
  type        = number
  default     = 30
}

variable "rds_multi_az" {
  description = "Multi-AZ"
  type        = bool
  default     = true
}

variable "rds_deletion_protection" {
  description = "Deletion protection"
  type        = bool
  default     = true
}

variable "rds_skip_final_snapshot" {
  description = "Skip final snapshot"
  type        = bool
  default     = false
}

variable "rds_parameters" {
  description = "RDS parameters"
  type = list(object({
    name  = string
    value = string
  }))
  default = []
}
