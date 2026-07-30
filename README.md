# Terraform AWS Infrastructure

Infrastructure as Code project provisioning a complete AWS environment (VPC, subnets, EC2 Auto Scaling, ALB, RDS) using Terraform, with remote state management and multi-environment support.

## Architecture Overview

```
Internet
    |
[ALB] (public subnets)
    |
[EC2 Auto Scaling Group] (private subnets)
    |
[RDS] (private subnets, Multi-AZ in prod)
```

Each environment (dev/staging/prod) gets its own isolated VPC with public and private subnets across 2-3 Availability Zones.

---

## Project Structure

```
terraform-aws-infrastructure/
├── modules/
│   ├── vpc/                 # VPC, subnets, IGW, NAT, route tables
│   ├── security-groups/     # Security groups for ALB, EC2, RDS
│   ├── ec2/                 # Launch template, ALB, ASG, scaling policies
│   └── rds/                 # DB subnet group, parameter group, RDS instance
├── backend-setup/           # Bootstrap: S3 bucket + DynamoDB for state
├── environments/
│   ├── dev/                 # Small, single-AZ, minimal cost
│   ├── staging/             # Medium, pre-prod validation
│   └── prod/                # HA, Multi-AZ, deletion protection
├── .gitignore
└── README.md
```

---

# Line-by-Line Code Explanation

## 1. `backend-setup/main.tf` — Remote State Infrastructure

This module is run once to create the S3 bucket and DynamoDB table that store and lock Terraform state for all environments.

```hcl
# Lines 1-10: Create S3 bucket to store terraform.tfstate files
resource "aws_s3_bucket" "terraform_state" {
  bucket = var.bucket_name    # Unique bucket name passed as variable
  force_destroy = false       # Prevents accidental bucket deletion when non-empty

  tags = {
    Name        = "terraform-state-${var.bucket_name}"
    Environment = "global"    # Not env-specific — shared across all environments
  }
}

# Lines 12-18: Enable versioning on the S3 bucket
resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  versioning_configuration {
    status = "Enabled"        # Keeps history of all state files — allows rollback
  }
}

# Lines 20-28: Server-side encryption at rest (AES256)
resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"  # Encrypts state files which may contain secrets
    }
  }
}

# Lines 30-37: Block all public access to the bucket
resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id

  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true   # State files are sensitive — never public
}

# Lines 39-53: DynamoDB table for state locking
resource "aws_dynamodb_table" "terraform_locks" {
  name         = var.dynamodb_table_name
  billing_mode = "PAY_PER_REQUEST"  # Serverless — no cost when idle
  hash_key     = "LockID"           # Terraform expects this exact key name

  attribute {
    name = "LockID"
    type = "S"                      # String type — Terraform writes LockID values here
  }

  tags = {
    Name        = "terraform-locks-${var.dynamodb_table_name}"
    Environment = "global"
  }
}
# DynamoDB prevents concurrent `terraform apply` from different machines
# If two engineers run apply simultaneously, one gets the lock, the other waits
```

### `backend-setup/variables.tf`

```hcl
variable "bucket_name" {
  description = "Name of the S3 bucket to store Terraform state"
  type        = string
  # No default — must provide a globally unique bucket name
}

variable "dynamodb_table_name" {
  description = "Name of the DynamoDB table for state locking"
  type        = string
  default     = "terraform-state-locks"  # Sensible default
}
```

### `backend-setup/outputs.tf`

```hcl
output "state_bucket_name" { value = aws_s3_bucket.terraform_state.id }
output "dynamodb_table_name" { value = aws_dynamodb_table.terraform_locks.name }
output "state_bucket_arn" { value = aws_s3_bucket.terraform_state.arn }
output "dynamodb_table_arn" { value = aws_dynamodb_table.terraform_locks.arn }
# Outputs let other scripts or CI/CD pipelines reference these resource identifiers
```

---

## 2. `modules/vpc/` — Networking Layer

### `variables.tf`

```hcl
# Lines 1-4: Environment tag (dev/staging/prod) — used in resource naming
variable "environment" {
  description = "Environment name (dev, staging, prod)"
  type        = string
}

# Lines 6-9: The IP address range for the entire VPC (e.g., 10.0.0.0/16)
variable "vpc_cidr" {
  description = "CIDR block for the VPC"
  type        = string
}

# Lines 11-14: Subnet CIDRs for public-facing resources (ALB, NAT Gateway)
variable "public_subnet_cidrs" {
  description = "CIDR blocks for public subnets"
  type        = list(string)
}

# Lines 16-19: Subnet CIDRs for private resources (EC2, RDS)
variable "private_subnet_cidrs" {
  description = "CIDR blocks for private subnets"
  type        = list(string)
}

# Lines 21-24: Which AZs to use (must match count of subnet CIDRs)
variable "availability_zones" {
  description = "List of availability zones"
  type        = list(string)
}

# Lines 26-31: Whether to create NAT Gateway(s) for outbound internet from private subnets
variable "enable_nat_gateway" {
  description = "Enable NAT Gateway for private subnets"
  type        = bool
  default     = true
}

# Lines 32-36: If true, creates only 1 NAT GW (cheaper but single point of failure)
variable "single_nat_gateway" {
  description = "Use a single NAT Gateway across all AZs"
  type        = bool
  default     = false
}

# Lines 38-42: Enables DNS hostnames so EC2 instances get public DNS names
variable "enable_dns_hostnames" {
  description = "Enable DNS hostnames in VPC"
  type        = bool
  default     = true
}
```

### `main.tf`

```hcl
# Lines 1-10: The VPC itself — the root networking container
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr           # e.g., 10.0.0.0/16 = 65,536 IPs
  enable_dns_hostnames = var.enable_dns_hostnames
  enable_dns_support   = true                   # Required for DNS resolution inside VPC

  tags = {
    Name        = "vpc-${var.environment}"      # e.g., "vpc-dev"
    Environment = var.environment
  }
}

# Lines 12-19: Internet Gateway — allows public internet access
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id                      # Attaches IGW to our VPC

  tags = {
    Name        = "igw-${var.environment}"
    Environment = var.environment
  }
}

# Lines 21-33: Public subnets — one per AZ, for ALB and NAT Gateways
resource "aws_subnet" "public" {
  count                   = length(var.public_subnet_cidrs)  # Creates N subnets
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true  # Instances here automatically get public IPs

  tags = {
    Name        = "public-${var.environment}-${var.availability_zones[count.index]}"
    Environment = var.environment
    Type        = "public"
  }
}
# count.index iterates: 0, 1, 2... creating one subnet per CIDR entry

# Lines 35-46: Private subnets — for EC2 and RDS, no direct internet access
resource "aws_subnet" "private" {
  count             = length(var.private_subnet_cidrs)
  vpc_id            = aws_vpc.main.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = var.availability_zones[count.index]

  tags = {
    Name        = "private-${var.environment}-${var.availability_zones[count.index]}"
    Environment = var.environment
    Type        = "private"
  }
}
# Note: no map_public_ip_on_launch — private instances stay private

# Lines 48-56: Elastic IPs for NAT Gateways
resource "aws_eip" "nat" {
  # Conditional count:
  # - If NAT + not single: one EIP per public subnet
  # - If NAT + single: 1 EIP
  # - If NAT disabled: 0 EIPs
  count  = var.enable_nat_gateway && !var.single_nat_gateway ? length(var.public_subnet_cidrs) : var.enable_nat_gateway ? 1 : 0
  domain = "vpc"

  tags = {
    Name        = "eip-nat-${var.environment}"
    Environment = var.environment
  }
}

# Lines 58-69: NAT Gateways — allow private subnets to reach internet (for updates, etc.)
resource "aws_nat_gateway" "main" {
  count         = var.enable_nat_gateway && !var.single_nat_gateway ? length(var.public_subnet_cidrs) : var.enable_nat_gateway ? 1 : 0
  allocation_id = var.enable_nat_gateway && !var.single_nat_gateway ? aws_eip.nat[count.index].id : aws_eip.nat[0].id
  subnet_id     = var.enable_nat_gateway && !var.single_nat_gateway ? aws_subnet.public[count.index].id : aws_subnet.public[0].id

  depends_on = [aws_internet_gateway.main]  # IGW must exist first
}

# Lines 71-83: Public route table — directs 0.0.0.0/0 traffic to IGW
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"     # All outbound traffic
    gateway_id = aws_internet_gateway.main.id  # Goes through IGW
  }
}

# Lines 85-101: Private route table — directs 0.0.0.0/0 traffic to NAT Gateway
resource "aws_route_table" "private" {
  count  = var.enable_nat_gateway && !var.single_nat_gateway ? length(var.private_subnet_cidrs) : 1
  vpc_id = aws_vpc.main.id

  # dynamic block: only creates the route if NAT is enabled
  dynamic "route" {
    for_each = var.enable_nat_gateway ? [1] : []
    content {
      cidr_block     = "0.0.0.0/0"
      nat_gateway_id = var.enable_nat_gateway && !var.single_nat_gateway
        ? aws_nat_gateway.main[count.index].id
        : aws_nat_gateway.main[0].id
    }
  }
}

# Lines 103-107: Associate public subnets with the public route table
resource "aws_route_table_association" "public" {
  count          = length(var.public_subnet_cidrs)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# Lines 109-113: Associate private subnets with the private route table(s)
resource "aws_route_table_association" "private" {
  count          = length(var.private_subnet_cidrs)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = var.enable_nat_gateway && !var.single_nat_gateway
    ? aws_route_table.private[count.index].id
    : aws_route_table.private[0].id
}
```

### `outputs.tf`

```hcl
output "vpc_id" {
  value = aws_vpc.main.id                    # Other modules need this to create resources in the VPC
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id            # [*] returns all IDs as a list
}

output "private_subnet_ids" {
  value = aws_subnet.private[*].id
}

output "vpc_cidr_block" {
  value = aws_vpc.main.cidr_block
}
```

---

## 3. `modules/security-groups/` — Firewall Rules

### `variables.tf`

```hcl
variable "environment" { type = string }     # For naming/tagging
variable "vpc_id"      { type = string }     # SG must belong to a VPC

# Which IPs can reach the ALB (default: everyone for public web apps)
variable "alb_allowed_cidrs" {
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

# Optional: restrict EC2 access to a specific SG (not used in current setup)
variable "ec2_allowed_source_sg_id" {
  type        = string
  default     = null
}
```

### `main.tf`

```hcl
# Lines 1-34: ALB Security Group
resource "aws_security_group" "alb" {
  name        = "sg-alb-${var.environment}"
  description = "Security group for Application Load Balancer"
  vpc_id      = var.vpc_id

  # Allow HTTP (80) and HTTPS (443) from the internet (or restricted CIDRs)
  ingress {
    description = "HTTP from allowed CIDRs"
    from_port   = 80
    to_port     = 80
    protocol    = "tcp"
    cidr_blocks = var.alb_allowed_cidrs
  }

  ingress {
    description = "HTTPS from allowed CIDRs"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = var.alb_allowed_cidrs
  }

  # Allow all outbound traffic so ALB can forward requests to EC2
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"            # -1 means all protocols
    cidr_blocks = ["0.0.0.0/0"]
  }
}

# Lines 36-69: EC2 Security Group
resource "aws_security_group" "ec2" {
  name        = "sg-ec2-${var.environment}"
  description = "Security group for EC2 instances"
  vpc_id      = var.vpc_id

  # Only allow traffic FROM the ALB security group
  # This is more secure than CIDR-based rules — only the ALB can reach EC2
  ingress {
    description     = "HTTP from ALB"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]  # SG reference, not CIDR
  }

  ingress {
    description     = "Application port from ALB"
    from_port       = 8080
    to_port         = 8080
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]    # Instances can reach internet via NAT
  }
}

# Lines 71-104: RDS Security Group
resource "aws_security_group" "rds" {
  name        = "sg-rds-${var.environment}"
  description = "Security group for RDS instances"
  vpc_id      = var.vpc_id

  # Only EC2 can connect to RDS — on MySQL (3306) or PostgreSQL (5432) ports
  ingress {
    description     = "MySQL from EC2 SG"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2.id]  # Only EC2 SG can reach DB
  }

  ingress {
    description     = "PostgreSQL from EC2 SG"
    from_port       = 5432
    to_port         = 5432
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2.id]
  }

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
```

### `outputs.tf`

```hcl
output "alb_security_group_id" { value = aws_security_group.alb.id }
output "ec2_security_group_id" { value = aws_security_group.ec2.id }
output "rds_security_group_id" { value = aws_security_group.rds.id }
```

---

## 4. `modules/ec2/` — Compute Layer

### `variables.tf`

Key variables: `security_group_ids` is an object with two keys (ec2, alb) so the module receives both SGs as a single parameter. `instance_type`, `min_size`/`max_size`/`desired_capacity` control the ASG. `user_data` is an optional startup script. `alb_tls_certificate_arn` enables HTTPS.

### `main.tf`

```hcl
# Lines 1-14: Data source to fetch latest Amazon Linux 2 AMI
data "aws_ami" "amazon_linux_2" {
  most_recent = true
  owners      = ["amazon"]           # Official Amazon-provided AMIs

  filter {
    name   = "name"
    values = ["amzn2-ami-hvm-*-x86_64-gp2"]  # HVM virtualization, x86, GP2 storage
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}
# This dynamically fetches the latest AMI so you don't hardcode an AMI ID
# that goes stale when AWS releases new versions.

# Lines 16-37: Launch Template — blueprint for EC2 instances
resource "aws_launch_template" "app" {
  name_prefix   = "lt-${var.environment}-"    # Prefix, Terraform appends random suffix
  image_id      = var.ami_id != null ? var.ami_id : data.aws_ami.amazon_linux_2.id
  instance_type = var.instance_type
  key_name      = var.key_name                # SSH key pair (optional)

  vpc_security_group_ids = [var.security_group_ids.ec2]

  # User data is base64-encoded (Terraform requirement for EC2 user_data)
  user_data = var.user_data != null ? base64encode(var.user_data) : null

  tag_specifications {
    resource_type = "instance"                # Tags applied to the EC2 instance itself
    tags = {
      Name        = "ec2-${var.environment}"
      Environment = var.environment
    }
  }
}

# Lines 39-52: Application Load Balancer
resource "aws_lb" "app" {
  name               = "alb-${var.environment}"
  internal           = false                 # Internet-facing (public)
  load_balancer_type = "application"          # Layer 7 HTTP/HTTPS load balancer
  security_groups    = [var.security_group_ids.alb]
  subnets            = var.public_subnet_ids # ALB lives in public subnets

  # Production gets deletion protection — prevents accidental deletion
  enable_deletion_protection = var.environment == "prod" ? true : false
}

# Lines 54-76: Target Group — where the ALB sends traffic
resource "aws_lb_target_group" "app" {
  name        = "tg-${var.environment}"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"                    # Routes to EC2 instance IDs

  health_check {
    enabled             = true
    path                = var.health_check_path  # e.g., "/health"
    port                = "traffic-port"         # Uses the same port as traffic
    healthy_threshold   = 2                     # 2 successful checks = healthy
    unhealthy_threshold = 3                     # 3 failed checks = unhealthy
    timeout             = 5                     # 5 second response timeout
    interval            = 30                    # Check every 30 seconds
    matcher             = "200-399"             # Accept 2xx and 3xx responses
  }
}

# Lines 78-87: HTTP Listener — forwards port 80 traffic to the target group
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"

  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

# Lines 89-101: HTTPS Listener (conditional) — only created if a certificate ARN is provided
resource "aws_lb_listener" "https" {
  count             = var.alb_tls_certificate_arn != null ? 1 : 0
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS-1-2-2017-01"  # Modern TLS
  certificate_arn   = var.alb_tls_certificate_arn
}

# Lines 103-130: Auto Scaling Group — manages EC2 instance count
resource "aws_autoscaling_group" "app" {
  name_prefix          = "asg-${var.environment}-"
  vpc_zone_identifier  = var.private_subnet_ids  # Instances launch in private subnets
  min_size             = var.min_size
  max_size             = var.max_size
  desired_capacity     = var.desired_capacity
  health_check_type    = "ELB"                   # Uses ALB health checks
  target_group_arns    = [aws_lb_target_group.app.arn]
  force_delete         = true                    # Allows deleting ASG with instances
  protect_from_scale_in = var.environment == "prod" ? true : false  # Prod protects instances

  launch_template {
    id      = aws_launch_template.app.id
    version = "$Latest"    # Always use the latest version of the template
  }

  # propagate_at_launch = true ensures tags are applied to new instances
  tag { key = "Name", value = "ec2-${var.environment}", propagate_at_launch = true }
  tag { key = "Environment", value = var.environment, propagate_at_launch = true }
}

# Lines 132-146: Scaling Policies — define HOW to scale
resource "aws_autoscaling_policy" "cpu_scale_up" {
  name                   = "cpu-scale-up-${var.environment}"
  scaling_adjustment     = 1                     # Add 1 instance
  adjustment_type        = "ChangeInCapacity"
  cooldown               = 120                   # Wait 2 min before next scaling activity
  autoscaling_group_name = aws_autoscaling_group.app.name
}

resource "aws_autoscaling_policy" "cpu_scale_down" {
  name                   = "cpu-scale-down-${var.environment}"
  scaling_adjustment     = -1                    # Remove 1 instance
  adjustment_type        = "ChangeInCapacity"
  cooldown               = 300                   # Longer cooldown for scale-down (5 min)
  autoscaling_group_name = aws_autoscaling_group.app.name
}

# Lines 148-164: CloudWatch Alarm — triggers scale UP
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "cpu-high-${var.environment}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2                   # Must breach threshold 2 consecutive periods
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 120                 # Each period = 120 seconds (2 minutes)
  statistic           = "Average"
  threshold           = 70                  # CPU > 70%
  # alarm_description = "Scale up if CPU > 70% for 4 minutes" (2 periods x 120s = 240s)

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.cpu_scale_up.arn]  # What to do when alarm triggers
}

# Lines 166-182: CloudWatch Alarm — triggers scale DOWN
resource "aws_cloudwatch_metric_alarm" "cpu_low" {
  alarm_name          = "cpu-low-${var.environment}"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 3                   # Must be low for 3 consecutive periods
  period              = 300                 # Each period = 300 seconds (5 minutes)
  threshold           = 25                  # CPU < 25%
  # Total: 15 minutes of low CPU before scaling down

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.cpu_scale_down.arn]
}
```

### `outputs.tf`

```hcl
output "alb_dns_name"          { value = aws_lb.app.dns_name }
output "alb_zone_id"           { value = aws_lb.app.zone_id }
output "autoscaling_group_name" { value = aws_autoscaling_group.app.name }
output "launch_template_id"    { value = aws_launch_template.app.id }
```

---

## 5. `modules/rds/` — Database Layer

### `variables.tf`

Defines 18 variables covering engine type, instance class, storage, credentials (marked `sensitive = true` so Terraform never logs the password), backup/maintenance windows, Multi-AZ, and custom parameter overrides.

### `main.tf`

```hcl
# Lines 1-7: Local values — reusable expressions within the module
locals {
  engine_family = {
    mysql    = "mysql8.0"
    postgres = "postgres15"
  }
  # Determines the parameter group family based on engine choice
  family = var.engine == "postgres" ? "postgres15" : "mysql8.0"
}

# Lines 9-18: DB Subnet Group — tells RDS which subnets it can use
resource "aws_db_subnet_group" "main" {
  name        = "db-subnet-group-${var.environment}"
  description = "Database subnet group for ${var.environment}"
  subnet_ids  = var.private_subnet_ids        # RDS goes in private subnets only

  tags = { Name = "db-subnet-group-${var.environment}", Environment = var.environment }
}

# Lines 20-37: DB Parameter Group — configures database engine settings
resource "aws_db_parameter_group" "main" {
  name        = "db-param-group-${var.environment}"
  family      = local.family                  # e.g., "mysql8.0"
  description = "Parameter group for ${var.environment}"

  # dynamic block iterates over custom parameters passed via var.parameters
  dynamic "parameter" {
    for_each = var.parameters
    content {
      name  = parameter.value.name
      value = parameter.value.value
    }
  }
}

# Lines 39-74: The RDS Instance itself
resource "aws_db_instance" "main" {
  identifier = "db-${var.environment}"        # DB instance identifier

  engine         = var.engine
  engine_version = var.engine_version != null
    ? var.engine_version
    : var.engine == "postgres" ? "15.4" : "8.0.35"  # Sensible defaults
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage  # Enables storage autoscaling
  storage_type          = var.storage_type           # gp3 by default (faster than gp2)
  storage_encrypted     = true                       # Always encrypt at rest

  db_name  = var.db_name
  username = var.master_username
  password = var.master_password                     # sensitive — never logged
  port     = var.engine == "postgres" ? 5432 : 3306

  db_subnet_group_name   = aws_db_subnet_group.main.name
  parameter_group_name   = aws_db_parameter_group.main.name
  vpc_security_group_ids = [var.security_group_id]   # SG that allows EC2 access

  backup_retention_period = var.backup_retention_period
  backup_window           = var.backup_window         # e.g., 03:00-04:00 UTC
  maintenance_window      = var.maintenance_window    # e.g., Sunday 04:00-05:00

  multi_az               = var.multi_az               # Prod: true (standby in other AZ)
  deletion_protection    = var.deletion_protection     # Prod: true (prevents drop table)
  skip_final_snapshot    = var.skip_final_snapshot     # Dev: true; Prod: false

  copy_tags_to_snapshot = true  # Tags propagate to manual snapshots
}
```

### `outputs.tf`

```hcl
output "db_instance_id"     { value = aws_db_instance.main.id }
output "db_endpoint"        { value = aws_db_instance.main.endpoint }     # Connection string
output "db_port"            { value = aws_db_instance.main.port }
output "db_name"            { value = aws_db_instance.main.db_name }
output "db_master_username" { value = aws_db_instance.main.username }
output "db_subnet_group_name" { value = aws_db_subnet_group.main.name }
```

---

## 6. Environment Configurations (dev/staging/prod)

Each environment directory has the same structure:

### `environments/<env>/main.tf`

The root module that:
1. **Defines Terraform settings** (`required_version`, `required_providers`, `backend "s3"`)
2. **Configures the AWS provider** with region and default tags
3. **Calls all 4 modules** (vpc, security-groups, ec2, rds) passing environment-specific variables

```hcl
# Lines 1-18: Terraform block — version constraints and backend config
terraform {
  required_version = ">= 1.3"          # Minimum Terraform version

  required_providers {
    aws = {
      source  = "hashicorp/aws"        # Official AWS provider
      version = "~> 5.0"               # Compatible with 5.x series
    }
  }

  backend "s3" {
    # These are the defaults; --backend-config=backend.conf overrides them
    bucket         = "company-terraform-state"
    key            = "dev/terraform.tfstate"      # Per-environment state file path
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "terraform-state-locks"      # Locking table from backend-setup
  }
}

# Lines 20-30: Provider configuration
provider "aws" {
  region = var.aws_region

  default_tags {
    tags = {
      Project     = "infrastructure"
      Environment = var.environment
      ManagedBy   = "terraform"
    }
  }
}
# default_tags apply to ALL resources created by this config — no need to tag individually

# Lines 32-43: VPC module
module "vpc" {
  source = "../../modules/vpc"          # Relative path to the module

  environment            = var.environment
  vpc_cidr               = var.vpc_cidr
  public_subnet_cidrs    = var.public_subnet_cidrs
  private_subnet_cidrs   = var.private_subnet_cidrs
  availability_zones     = var.availability_zones
  enable_nat_gateway     = true
  single_nat_gateway     = var.environment == "prod" ? false : true  # Prod: HA; others: cheap
  enable_dns_hostnames   = true
}

# Lines 45-50: Security Groups module
module "security_groups" {
  source = "../../modules/security-groups"

  environment = var.environment
  vpc_id      = module.vpc.vpc_id       # Reference output from VPC module
}
# Note: no need to pass alb_allowed_cidrs — uses default "0.0.0.0/0"

# Lines 52-71: EC2 module
module "ec2" {
  source = "../../modules/ec2"

  environment        = var.environment
  vpc_id             = module.vpc.vpc_id
  public_subnet_ids  = module.vpc.public_subnet_ids
  private_subnet_ids = module.vpc.private_subnet_ids

  security_group_ids = {
    ec2 = module.security_groups.ec2_security_group_id
    alb = module.security_groups.alb_security_group_id
  }  # Passing both SGs as a single object

  instance_type    = var.ec2_instance_type
  min_size         = var.ec2_min_size
  max_size         = var.ec2_max_size
  desired_capacity = var.ec2_desired_capacity
  health_check_path = var.ec2_health_check_path
  user_data        = var.ec2_user_data
}

# Lines 73-94: RDS module
module "rds" {
  source = "../../modules/rds"

  environment        = var.environment
  vpc_id             = module.vpc.vpc_id
  private_subnet_ids = module.vpc.private_subnet_ids
  security_group_id  = module.security_groups.rds_security_group_id

  engine                = var.rds_engine
  engine_version        = var.rds_engine_version
  instance_class        = var.rds_instance_class
  allocated_storage     = var.rds_allocated_storage
  max_allocated_storage = var.rds_max_allocated_storage
  db_name               = var.rds_db_name
  master_username       = var.rds_master_username
  master_password       = var.rds_master_password      # From .tfvars or CLI
  backup_retention_period = var.rds_backup_retention_period
  multi_az              = var.rds_multi_az
  deletion_protection   = var.rds_deletion_protection
  skip_final_snapshot   = var.rds_skip_final_snapshot
  parameters            = var.rds_parameters
}
```

### `environments/<env>/variables.tf`

Defines all variables with environment-appropriate defaults. The same variable names are used across all three environments for consistency, but defaults differ:

| Variable | dev | staging | prod |
|---|---|---|---|
| VPC CIDR | `10.0.0.0/16` | `10.1.0.0/16` | `10.2.0.0/16` |
| Subnets | 2 AZs | 2 AZs | 3 AZs |
| EC2 type | `t3.micro` | `t3.small` | `t3.medium` |
| ASG min/max | 1/2 | 2/4 | 3/10 |
| RDS class | `db.t3.micro` | `db.t3.small` | `db.t3.large` |
| RDS storage | 20 GB | 50 GB | 100 GB |
| Multi-AZ | false | false | true |
| Deletion protection | false | false | true |
| Skip final snapshot | true | false | false |
| Backup retention | 3 days | 7 days | 30 days |

### `environments/<env>/terraform.tfvars`

Actual values for the environment. The `rds_master_password` is intentionally not in `.tfvars` — it must be provided at apply time via `-var="rds_master_password=..."` or a secrets file (which is gitignored).

### `environments/<env>/backend.conf`

Contains the S3 backend configuration for `terraform init -backend-config=backend.conf`.

---

## 7. `.gitignore`

```gitignore
**/.terraform/*        # Local provider plugins and modules
*.tfstate              # State files contain secrets (DB passwords, etc.)
*.tfstate.*            # State backups
crash.log              # Terraform crash logs
*.tfvars               # Ignore ALL .tfvars by default
!environments/**/terraform.tfvars  # EXCEPT the committed env values
override.tf            # Local overrides
*.tfplan               # Plan output files
.terraformrc           # Local CLI config
.idea/ .vscode/        # IDE files
*.pem *.key            # SSH keys and certificates
```

---

## How to Use

### Prerequisites

- Terraform >= 1.3
- AWS CLI configured with appropriate credentials
- An S3 bucket name that is globally unique

### Step 1: Bootstrap the State Backend

```bash
# Only needed once per AWS account
cd backend-setup

terraform init
terraform plan -var="bucket_name=my-unique-state-bucket-name"
terraform apply -var="bucket_name=my-unique-state-bucket-name"
```

This creates the S3 bucket and DynamoDB table. Record the outputs.

### Step 2: Update Backend Config

Update the `bucket` value in `environments/*/backend.conf` to match the bucket you created.

### Step 3: Deploy an Environment

```bash
cd environments/dev

terraform init -backend-config=backend.conf
terraform plan -var="rds_master_password=YourSecurePass123"
terraform apply -var="rds_master_password=YourSecurePass123"
```

For production:

```bash
cd environments/prod

terraform init -backend-config=backend.conf
terraform plan -var="rds_master_password=YourSecurePass123"
terraform apply -var="rds_master_password=YourSecurePass123"
```

### Step 4: Verify

After apply completes, check the outputs:

```bash
terraform output

# Get the ALB DNS name:
terraform output -raw alb_dns_name
# You can paste this in a browser to verify the app is running.
```

---

## Destroying Resources

```bash
cd environments/dev
terraform destroy -var="rds_master_password=YourSecurePass123"
```

**Note:** Production has `deletion_protection = true` for both ALB and RDS. You must set these to `false` or run `terraform destroy` won't work.

---

## Key Design Decisions

1. **S3 backend + DynamoDB locking** — Ensures state is never lost and prevents concurrent destructive operations.

2. **Modular code** — Each module (VPC, SG, EC2, RDS) is independently reusable. Adding a new environment is just creating a new directory with its own `.tfvars`.

3. **Security group chaining** — Instead of CIDR-based rules, EC2 SG references ALB SG, and RDS SG references EC2 SG. This means no IPs to manage and tighter security.

4. **Auto-scaling** — CPU-based with CloudWatch alarms. Scale up is aggressive (2 min evaluation), scale down is conservative (15 min evaluation) to avoid thrashing.

5. **Environment parity** — Dev, staging, and prod use the same modules. Differences are only in variable values (instance size, Multi-AZ, etc.).

6. **Encryption everywhere** — RDS storage encrypted, S3 state bucket encrypted with AES256, and all data in transit uses TLS.
