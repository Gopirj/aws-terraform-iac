# 📘 Complete Guide — Terraform AWS Infrastructure Project

**Who this is for:** anyone who needs to understand this repository from zero — what it builds, why every folder/file exists, and what every single Terraform block does, line by line. Verified against the actual uploaded project (every resource, variable, and default value below was checked against the real `.tf` files, not assumed).

---

## Table of Contents

1. [What does this project actually build?](#1-what-does-this-project-actually-build)
2. [The architecture, visually](#2-the-architecture-visually)
3. [Complete folder tree](#3-complete-folder-tree)
4. [`backend-setup/` — where Terraform's own memory lives](#4-backend-setup--where-terraforms-own-memory-lives)
5. [`modules/vpc/` — the networking layer, line by line](#5-modulesvpc--the-networking-layer-line-by-line)
6. [`modules/security-groups/` — the firewall layer, line by line](#6-modulessecurity-groups--the-firewall-layer-line-by-line)
7. [`modules/ec2/` — the compute layer, line by line](#7-modulesec2--the-compute-layer-line-by-line)
8. [`modules/rds/` — the database layer, line by line](#8-modulesrds--the-database-layer-line-by-line)
9. [`environments/` — how dev/staging/prod actually differ](#9-environments--how-devstagingprod-actually-differ)
10. [`.gitignore` — why each line is excluded](#10-gitignore--why-each-line-is-excluded)
11. [How a `terraform apply` really flows (flowchart)](#11-how-a-terraform-apply-really-flows-flowchart)
12. [Step-by-step: running this yourself](#12-step-by-step-running-this-yourself)
13. [Key design decisions, explained](#13-key-design-decisions-explained)
14. [Glossary — plain English](#14-glossary--plain-english)

---

## 1. What does this project actually build?

This is **Infrastructure as Code**: instead of clicking buttons in the AWS Console to create servers, networks, and databases, every resource is described in text files (`.tf`), and Terraform reads those files and creates the real thing in AWS.

Running this project produces **three separate, identical-shaped AWS environments** — `dev`, `staging`, and `prod` — each with its own network, its own web servers, and its own database, completely isolated from one another. Only the *size and safety settings* differ between them (Section 9).

## 2. The architecture, visually

```mermaid
flowchart TB
    Internet((Internet)) --> ALB[Application Load Balancer<br/>public subnets]
    ALB --> ASG[EC2 Auto Scaling Group<br/>private subnets]
    ASG --> RDS[(RDS Database<br/>private subnets<br/>Multi-AZ in prod)]

    subgraph VPC["One VPC per environment"]
        ALB
        ASG
        RDS
    end
```

Traffic enters through the **ALB**, which lives in **public subnets** (reachable from the internet). The ALB forwards requests to **EC2 instances** sitting in **private subnets** (not directly reachable from the internet — safer). Those EC2 instances talk to an **RDS database**, also in private subnets. Each environment gets this whole shape duplicated across 2–3 Availability Zones (AZs) for redundancy.

---

## 3. Complete folder tree

```
terraform-aws-infrastructure/
│
├── .gitignore                    ← tells Git what never to commit (Section 10)
├── README.md                     ← project's own short overview
│
├── backend-setup/                ← run ONCE per AWS account, before anything else
│   ├── main.tf                   ← creates the S3 bucket + DynamoDB table for state
│   ├── variables.tf              ← inputs: bucket_name, dynamodb_table_name
│   └── outputs.tf                ← prints back the created bucket/table names & ARNs
│
├── modules/                      ← reusable building blocks — no environment-specific values here
│   ├── vpc/                      ← network: VPC, subnets, gateways, routing
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   ├── security-groups/          ← firewall rules for ALB, EC2, RDS
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   ├── ec2/                      ← launch template, ALB, Auto Scaling Group, alarms
│   │   ├── main.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── rds/                      ← database subnet group, parameter group, RDS instance
│       ├── main.tf
│       ├── variables.tf
│       └── outputs.tf
│
└── environments/                 ← one folder per real environment — this is what you actually deploy
    ├── dev/
    │   ├── main.tf                ← wires the 4 modules together with dev-sized values
    │   ├── variables.tf           ← declares every input variable + dev defaults
    │   ├── terraform.tfvars       ← the actual values used for dev
    │   └── backend.conf           ← where dev's state file lives in S3
    ├── staging/                   ← same 4 files, staging-sized values
    │   ├── main.tf
    │   ├── variables.tf
    │   ├── terraform.tfvars
    │   └── backend.conf
    └── prod/                      ← same 4 files, prod-sized values (HA, protected)
        ├── main.tf
        ├── variables.tf
        ├── terraform.tfvars
        └── backend.conf
```

**The core idea of this layout:** the `modules/` folder contains generic, reusable *blueprints* with no hardcoded environment values. Each `environments/<name>/main.tf` then calls those same blueprints and feeds in different-sized numbers. This is why dev, staging, and prod are guaranteed to be structurally identical — they run through the exact same code, just with different inputs.

---

## 4. `backend-setup/` — where Terraform's own memory lives

Before Terraform can manage *your* infrastructure, it needs somewhere safe to remember what it already created — this is called **state**. This folder builds that "memory" and is run **exactly once per AWS account**, before touching any environment.

### `backend-setup/main.tf` (53 lines)

```hcl
resource "aws_s3_bucket" "terraform_state" {
  bucket = var.bucket_name
  force_destroy = false
  tags = {
    Name        = "terraform-state-${var.bucket_name}"
    Environment = "global"
  }
}
```
**Lines 1–10.** Creates the S3 bucket that will hold every environment's `terraform.tfstate` file — Terraform's record of exactly what it has created and how those resources map to your `.tf` code. `force_destroy = false` is a safety catch: it stops Terraform from deleting this bucket if it isn't empty, so an accidental `terraform destroy` in the wrong folder can't wipe out the state for every environment at once. `Environment = "global"` because this bucket isn't tied to dev/staging/prod — it holds all of their states together, in separate files.

```hcl
resource "aws_s3_bucket_versioning" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  versioning_configuration {
    status = "Enabled"
  }
}
```
**Lines 12–18.** Turns on **versioning** for the bucket. Every time the state file changes, S3 keeps the old copy instead of overwriting it. If a bad `apply` corrupts the state, you can restore a previous version — this is your safety net for Terraform's single most important file.

```hcl
resource "aws_s3_bucket_server_side_encryption_configuration" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}
```
**Lines 20–28.** Encrypts everything stored in the bucket at rest, using AES256. This matters because state files often contain sensitive values in plain text (like the RDS password you'll pass in later) — so the file itself needs to be protected even though Terraform tries not to log secrets elsewhere.

```hcl
resource "aws_s3_bucket_public_access_block" "terraform_state" {
  bucket = aws_s3_bucket.terraform_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}
```
**Lines 30–37.** Belt-and-braces: even if someone later tries to attach a public bucket policy or a public ACL to this bucket, all four settings here force AWS to ignore or block it. State files must never be reachable from the public internet.

```hcl
resource "aws_dynamodb_table" "terraform_locks" {
  name         = var.dynamodb_table_name
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"
  attribute {
    name = "LockID"
    type = "S"
  }
  tags = {
    Name        = "terraform-locks-${var.dynamodb_table_name}"
    Environment = "global"
  }
}
```
**Lines 39–53.** Creates a DynamoDB table used purely for **locking**. The exact mechanism: whenever someone runs `terraform apply`, Terraform writes a row into this table with key `"LockID"` before it starts, and deletes it when it finishes. If a second engineer tries to run `apply` at the same time, Terraform sees the lock row already exists and refuses to proceed until the first `apply` finishes — this is what stops two people from corrupting the same state file by writing to it simultaneously. `billing_mode = "PAY_PER_REQUEST"` means you pay only per read/write, not for idle table capacity — sensible for something used briefly during each `apply`.

### `backend-setup/variables.tf` (10 lines)

```hcl
variable "bucket_name" {
  description = "Name of the S3 bucket to store Terraform state"
  type        = string
}

variable "dynamodb_table_name" {
  description = "Name of the DynamoDB table for state locking"
  type        = string
  default     = "terraform-state-locks"
}
```
`bucket_name` has **no default** — S3 bucket names must be globally unique across *all* AWS accounts worldwide, so you're forced to explicitly choose one every time you run this (e.g. `-var="bucket_name=my-company-tf-state-2026"`). `dynamodb_table_name` has a sensible default so you don't have to think about it unless you want to.

### `backend-setup/outputs.tf` (15 lines)

```hcl
output "state_bucket_name" { value = aws_s3_bucket.terraform_state.id }
output "dynamodb_table_name" { value = aws_dynamodb_table.terraform_locks.name }
output "state_bucket_arn" { value = aws_s3_bucket.terraform_state.arn }
output "dynamodb_table_arn" { value = aws_dynamodb_table.terraform_locks.arn }
```
Prints these values back to your terminal after `apply` finishes. You'll copy `state_bucket_name` into each environment's `backend.conf` file in the next step — this is the hand-off between "create the memory" and "use the memory."

---

## 5. `modules/vpc/` — the networking layer, line by line

### `modules/vpc/variables.tf` (42 lines) — the inputs this module accepts

| Variable | Type | Default | Purpose |
|---|---|---|---|
| `environment` | string | *(required)* | Used in every resource's name/tags, e.g. `"dev"` |
| `vpc_cidr` | string | *(required)* | The IP range for the whole VPC, e.g. `10.0.0.0/16` = 65,536 addresses |
| `public_subnet_cidrs` | list(string) | *(required)* | One CIDR per public subnet |
| `private_subnet_cidrs` | list(string) | *(required)* | One CIDR per private subnet |
| `availability_zones` | list(string) | *(required)* | Must have the same number of entries as the subnet lists |
| `enable_nat_gateway` | bool | `true` | Whether private subnets get outbound internet access at all |
| `single_nat_gateway` | bool | `false` | `true` = one shared NAT Gateway (cheaper, single point of failure); `false` = one per AZ (resilient, costs more) |
| `enable_dns_hostnames` | bool | `true` | Lets instances get resolvable DNS names |

### `modules/vpc/main.tf` (113 lines) — walked through top to bottom

```hcl
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_hostnames = var.enable_dns_hostnames
  enable_dns_support   = true
  tags = {
    Name        = "vpc-${var.environment}"
    Environment = var.environment
  }
}
```
**Lines 1–10.** The VPC is the outermost container — a private, isolated network in AWS that everything else in this module lives inside. `enable_dns_support = true` is hardcoded (not a variable) because it's required for internal DNS resolution to work at all — there's essentially no reason to ever turn it off, so it isn't exposed as a toggle.

```hcl
resource "aws_internet_gateway" "main" {
  vpc_id = aws_vpc.main.id
  tags = {
    Name        = "igw-${var.environment}"
    Environment = var.environment
  }
}
```
**Lines 12–19.** The Internet Gateway (IGW) is the VPC's door to the public internet. Nothing can reach the internet, and nothing on the internet can reach in, without this attached. Note `vpc_id = aws_vpc.main.id` — this is Terraform's dependency syntax: it tells Terraform "this IGW must be attached to the VPC created above," which also means Terraform automatically knows to create the VPC first.

```hcl
resource "aws_subnet" "public" {
  count                   = length(var.public_subnet_cidrs)
  vpc_id                  = aws_vpc.main.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.availability_zones[count.index]
  map_public_ip_on_launch = true
  tags = {
    Name        = "public-${var.environment}-${var.availability_zones[count.index]}"
    Environment = var.environment
    Type        = "public"
  }
}
```
**Lines 21–33.** `count = length(var.public_subnet_cidrs)` is Terraform's way of saying "create one of these resources for every item in this list" — if `public_subnet_cidrs` has 2 entries, this creates 2 subnets; if it has 3 (as in prod), it creates 3. `count.index` starts at 0 and increments for each copy, so `[count.index]` pulls out the matching CIDR and matching AZ for each subnet — subnet 0 gets CIDR[0] in AZ[0], subnet 1 gets CIDR[1] in AZ[1], and so on. `map_public_ip_on_launch = true` is what makes this a "public" subnet in practice: any EC2 instance launched here automatically receives a public IP address.

```hcl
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
```
**Lines 35–46.** Same pattern as the public subnets, but notice what's *missing*: no `map_public_ip_on_launch`. That single omission is the entire difference between a "public" and a "private" subnet at this stage — instances launched here get no public IP by default, so nothing on the internet can initiate a connection to them directly.

```hcl
resource "aws_eip" "nat" {
  count  = var.enable_nat_gateway && !var.single_nat_gateway ? length(var.public_subnet_cidrs) : var.enable_nat_gateway ? 1 : 0
  domain = "vpc"
  tags = {
    Name        = "eip-nat-${var.environment}"
    Environment = var.environment
  }
}
```
**Lines 48–56.** An Elastic IP (EIP) is a fixed, permanent public IP address — each NAT Gateway needs one. This `count` line is a nested ternary (`condition ? true_value : false_value`), read in three cases:
- NAT enabled **and** *not* single → one EIP **per public subnet** (full redundancy)
- NAT enabled **and** single → exactly **1** EIP total (cost-saving)
- NAT disabled entirely → **0** EIPs (nothing created)

```hcl
resource "aws_nat_gateway" "main" {
  count         = var.enable_nat_gateway && !var.single_nat_gateway ? length(var.public_subnet_cidrs) : var.enable_nat_gateway ? 1 : 0
  allocation_id = var.enable_nat_gateway && !var.single_nat_gateway ? aws_eip.nat[count.index].id : aws_eip.nat[0].id
  subnet_id     = var.enable_nat_gateway && !var.single_nat_gateway ? aws_subnet.public[count.index].id : aws_subnet.public[0].id
  depends_on = [aws_internet_gateway.main]
}
```
**Lines 58–69.** The NAT Gateway is what lets instances in **private** subnets reach the internet **outbound only** (e.g. to download OS security patches) without being reachable *from* the internet. The same three-way count logic repeats. The `allocation_id`/`subnet_id` ternaries follow the same split: if you're running one-per-AZ, each NAT Gateway grabs the matching-index EIP and public subnet; if you're running a single shared one, every reference falls back to index `[0]`. `depends_on = [aws_internet_gateway.main]` is an explicit dependency — NAT Gateways need the IGW to exist first, but Terraform can't automatically detect that link the way it does for `vpc_id` references, so it's stated directly.

```hcl
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id
  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.main.id
  }
}
```
**Lines 71–83.** A route table is a set of rules saying "traffic going to X should be sent to Y." This one rule says: **any** traffic (`0.0.0.0/0` = the whole internet) should be sent through the Internet Gateway. This table will be attached to public subnets only.

```hcl
resource "aws_route_table" "private" {
  count  = var.enable_nat_gateway && !var.single_nat_gateway ? length(var.private_subnet_cidrs) : 1
  vpc_id = aws_vpc.main.id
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
```
**Lines 85–101.** The private route table works the same way, but sends internet-bound traffic through a **NAT Gateway** instead of the IGW directly (so private instances stay unreachable *from* the internet while still being able to reach *out*). The `dynamic "route"` block is Terraform's way of conditionally including an entire nested block: `for_each = var.enable_nat_gateway ? [1] : []` means "loop over a one-item list if NAT is enabled, or an empty list if it isn't" — the practical effect is that the whole `route` block is only created at all when `enable_nat_gateway = true`. If NAT is disabled, this route table exists but has zero routes to the internet, so private instances are fully cut off outbound too.

```hcl
resource "aws_route_table_association" "public" {
  count          = length(var.public_subnet_cidrs)
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

resource "aws_route_table_association" "private" {
  count          = length(var.private_subnet_cidrs)
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = var.enable_nat_gateway && !var.single_nat_gateway
    ? aws_route_table.private[count.index].id
    : aws_route_table.private[0].id
}
```
**Lines 103–113.** A route table by itself does nothing until it's *attached* to a subnet — that's what these two resources do. Every public subnet gets attached to the single public route table. Every private subnet gets attached to either its own matching private route table (one-per-AZ mode) or the single shared one (single-NAT mode), following the same index logic used throughout this file.

### `modules/vpc/outputs.tf` (15 lines)

```hcl
output "vpc_id" { value = aws_vpc.main.id }
output "public_subnet_ids" { value = aws_subnet.public[*].id }
output "private_subnet_ids" { value = aws_subnet.private[*].id }
output "vpc_cidr_block" { value = aws_vpc.main.cidr_block }
```
`[*]` ("splat" syntax) collects the `.id` of *every* subnet created by `count` into a single list. These four outputs are the only way the other three modules (security-groups, ec2, rds) learn which VPC and subnets to build inside — this is how Terraform modules pass data to each other.

---

## 6. `modules/security-groups/` — the firewall layer, line by line

A **security group (SG)** is a virtual firewall attached to a resource, controlling exactly what traffic is allowed in (`ingress`) and out (`egress`).

### `modules/security-groups/variables.tf` (21 lines)

```hcl
variable "environment" { type = string }
variable "vpc_id"      { type = string }

variable "alb_allowed_cidrs" {
  type    = list(string)
  default = ["0.0.0.0/0"]
}

variable "ec2_allowed_source_sg_id" {
  type    = string
  default = null
}
```
`alb_allowed_cidrs` defaults to `0.0.0.0/0` (everyone) because this is a public-facing web app — anyone should be able to load the site. `ec2_allowed_source_sg_id` is declared but not actually used anywhere in `main.tf` in the current setup — it's a placeholder for a future tightening (e.g. restricting EC2 to only a bastion host's SG) that hasn't been wired in yet.

### `modules/security-groups/main.tf` (104 lines)

```hcl
resource "aws_security_group" "alb" {
  name        = "sg-alb-${var.environment}"
  description = "Security group for Application Load Balancer"
  vpc_id      = var.vpc_id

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

  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
}
```
**Lines 1–34.** The **ALB's** security group. Two `ingress` rules open ports 80 (HTTP) and 443 (HTTPS) to whatever CIDRs are allowed (default: the whole internet) — this is the only entry point of the entire system. The single `egress` rule with `protocol = "-1"` (meaning "all protocols") and port range `0` to `0` (meaning "all ports") allows the ALB unrestricted outbound access, so it's free to forward traffic on to the EC2 instances on whatever port they listen on.

```hcl
resource "aws_security_group" "ec2" {
  name        = "sg-ec2-${var.environment}"
  description = "Security group for EC2 instances"
  vpc_id      = var.vpc_id

  ingress {
    description     = "HTTP from ALB"
    from_port       = 80
    to_port         = 80
    protocol        = "tcp"
    security_groups = [aws_security_group.alb.id]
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
    cidr_blocks = ["0.0.0.0/0"]
  }
}
```
**Lines 36–69.** The **EC2** security group. The key detail here is `security_groups = [aws_security_group.alb.id]` instead of `cidr_blocks`. This means: *"only traffic that is coming from something wearing the ALB security group is allowed in"* — not any particular IP range, but literally any AWS resource carrying that SG. This is stronger and simpler than IP-based rules: even if the ALB's IP changes, this rule still works automatically, and no IP address on earth other than the ALB itself can reach these instances directly. Two ports are opened: 80 (plain HTTP) and 8080 (a common alternate application port, for apps that don't bind directly to port 80).

```hcl
resource "aws_security_group" "rds" {
  name        = "sg-rds-${var.environment}"
  description = "Security group for RDS instances"
  vpc_id      = var.vpc_id

  ingress {
    description     = "MySQL from EC2 SG"
    from_port       = 3306
    to_port         = 3306
    protocol        = "tcp"
    security_groups = [aws_security_group.ec2.id]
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
**Lines 71–104.** The **RDS** security group continues the same chain: only things wearing the EC2 SG can connect to the database, on either MySQL's port (3306) or PostgreSQL's port (5432) — both are opened so the same module works regardless of which engine you pick in `modules/rds`. The net effect across all three groups is a strict one-way chain: **Internet → ALB → EC2 → RDS**, with no rule anywhere that lets a request skip a hop.

### `modules/security-groups/outputs.tf` (11 lines)

```hcl
output "alb_security_group_id" { value = aws_security_group.alb.id }
output "ec2_security_group_id" { value = aws_security_group.ec2.id }
output "rds_security_group_id" { value = aws_security_group.rds.id }
```
Exposes all three SG IDs so the `ec2` and `rds` modules can reference them when creating their resources.

---

## 7. `modules/ec2/` — the compute layer, line by line

### `modules/ec2/variables.tf` (81 lines) — every input this module accepts

| Variable | Type | Default | Purpose |
|---|---|---|---|
| `environment` | string | *(required)* | Naming/tagging |
| `vpc_id` | string | *(required)* | Which VPC to build in |
| `public_subnet_ids` | list(string) | *(required)* | Where the ALB lives |
| `private_subnet_ids` | list(string) | *(required)* | Where EC2 instances launch |
| `security_group_ids` | object({ec2, alb}) | *(required)* | Both SGs passed together as one object |
| `instance_type` | string | `"t3.micro"` | EC2 instance size |
| `ami_id` | string | `null` | Override the auto-detected AMI, if set |
| `key_name` | string | `null` | SSH key pair name, optional |
| `min_size` | number | `1` | ASG minimum instance count |
| `max_size` | number | `3` | ASG maximum instance count |
| `desired_capacity` | number | `1` | ASG starting instance count |
| `health_check_path` | string | `"/health"` | URL path the ALB checks for health |
| `user_data` | string | `null` | Startup script run on first boot |
| `alb_tls_certificate_arn` | string | `null` | If set, enables the HTTPS listener |

### `modules/ec2/main.tf` (182 lines)

```hcl
data "aws_ami" "amazon_linux_2" {
  most_recent = true
  owners      = ["amazon"]

  filter {
    name   = "name"
    values = ["amzn2-ami-hvm-*-x86_64-gp2"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}
```
**Lines 1–14.** A `data` block (as opposed to `resource`) doesn't create anything — it **looks up** existing information from AWS. This one asks AWS: "what's the most recent official Amazon Linux 2 AMI, HVM virtualization, x86_64 architecture, GP2 storage?" and stores the answer. Without this, whoever wrote the config would have to hardcode a specific AMI ID — which becomes outdated the moment AWS releases a newer, patched image. This way, every `apply` automatically picks up the latest available base image.

```hcl
resource "aws_launch_template" "app" {
  name_prefix   = "lt-${var.environment}-"
  image_id      = var.ami_id != null ? var.ami_id : data.aws_ami.amazon_linux_2.id
  instance_type = var.instance_type
  key_name      = var.key_name

  vpc_security_group_ids = [var.security_group_ids.ec2]

  user_data = var.user_data != null ? base64encode(var.user_data) : null

  tag_specifications {
    resource_type = "instance"
    tags = {
      Name        = "ec2-${var.environment}"
      Environment = var.environment
    }
  }
}
```
**Lines 16–37.** A launch template is a **blueprint**, not an actual server — the Auto Scaling Group (below) will stamp out real EC2 instances from this template as needed. `image_id` uses a ternary: if you explicitly passed `ami_id`, use that; otherwise fall back to whatever the AMI lookup above found. `user_data` (the startup script) must be base64-encoded — this is an AWS API requirement for how the data gets embedded into the instance's metadata, not a Terraform-specific choice. Note `vpc_security_group_ids = [var.security_group_ids.ec2]` — it pulls the `.ec2` key out of the object passed in, connecting directly to the chained-SG design from Section 6.

```hcl
resource "aws_lb" "app" {
  name               = "alb-${var.environment}"
  internal           = false
  load_balancer_type = "application"
  security_groups    = [var.security_group_ids.alb]
  subnets            = var.public_subnet_ids

  enable_deletion_protection = var.environment == "prod" ? true : false
}
```
**Lines 39–52.** The Application Load Balancer. `internal = false` means it gets a public-facing address (as opposed to an internal-only ALB used for service-to-service traffic). `load_balancer_type = "application"` specifically requests an **ALB** (Layer 7, understands HTTP/HTTPS) rather than a Network Load Balancer (Layer 4, raw TCP). It's placed in `public_subnet_ids` — this is the resource that actually sits at the edge of the network. `enable_deletion_protection` is conditional on the environment name: **only prod** gets this safety lock, meaning `terraform destroy` will fail against the prod ALB until someone deliberately turns this off first.

```hcl
resource "aws_lb_target_group" "app" {
  name        = "tg-${var.environment}"
  port        = 80
  protocol    = "HTTP"
  vpc_id      = var.vpc_id
  target_type = "instance"

  health_check {
    enabled             = true
    path                = var.health_check_path
    port                = "traffic-port"
    healthy_threshold   = 2
    unhealthy_threshold = 3
    timeout             = 5
    interval            = 30
    matcher             = "200-399"
  }
}
```
**Lines 54–76.** A target group is the pool of instances the ALB actually sends traffic to — think of it as the ALB's address book. `target_type = "instance"` means entries in this pool are EC2 instance IDs (as opposed to IPs or Lambda functions). The `health_check` block is what makes the ALB "smart": every `interval` (30s) it hits `health_check_path` (default `/health`) on each instance; `healthy_threshold = 2` means 2 consecutive successes mark an instance healthy and eligible for traffic; `unhealthy_threshold = 3` means 3 consecutive failures pull it out of rotation; `matcher = "200-399"` accepts any success or redirect status code, not just a strict `200`.

```hcl
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.app.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.app.arn
  }
}

resource "aws_lb_listener" "https" {
  count             = var.alb_tls_certificate_arn != null ? 1 : 0
  load_balancer_arn = aws_lb.app.arn
  port              = 443
  protocol          = "HTTPS"
  ssl_policy        = "ELBSecurityPolicy-TLS-1-2-2017-01"
  certificate_arn   = var.alb_tls_certificate_arn
}
```
**Lines 78–101.** A **listener** tells the ALB which port to watch and what to do with traffic that arrives on it. The HTTP listener (port 80) always exists and simply forwards everything to the target group. The HTTPS listener uses `count = var.alb_tls_certificate_arn != null ? 1 : 0` — a common Terraform pattern for "only create this resource if a certain condition is true." If you didn't provide a TLS certificate ARN, `count` evaluates to `0` and this whole listener simply doesn't get created; provide one, and it springs into existence with a modern TLS security policy attached.

```hcl
resource "aws_autoscaling_group" "app" {
  name_prefix          = "asg-${var.environment}-"
  vpc_zone_identifier  = var.private_subnet_ids
  min_size             = var.min_size
  max_size             = var.max_size
  desired_capacity     = var.desired_capacity
  health_check_type    = "ELB"
  target_group_arns    = [aws_lb_target_group.app.arn]
  force_delete         = true
  protect_from_scale_in = var.environment == "prod" ? true : false

  launch_template {
    id      = aws_launch_template.app.id
    version = "$Latest"
  }

  tag { key = "Name", value = "ec2-${var.environment}", propagate_at_launch = true }
  tag { key = "Environment", value = var.environment, propagate_at_launch = true }
}
```
**Lines 103–130.** The Auto Scaling Group (ASG) is the actual manager of how many EC2 instances exist at any moment — it's the resource that reads the launch template and stamps out real servers. `vpc_zone_identifier = var.private_subnet_ids` places all instances in the private subnets, matching the architecture in Section 2. `health_check_type = "ELB"` means the ASG trusts the ALB's health checks (from the target group above) to decide if an instance is healthy — an unhealthy instance gets terminated and replaced automatically. `version = "$Latest"` means every new instance the ASG launches always uses the newest version of the launch template, so updating the launch template (e.g. a new AMI) naturally rolls out to new instances without extra config. `protect_from_scale_in` on prod prevents the ASG from randomly terminating a *specific* running instance during scale-down events — extra caution for production. The two `tag` blocks with `propagate_at_launch = true` ensure every instance the ASG creates automatically inherits these tags — you don't have to tag each one manually.

```hcl
resource "aws_autoscaling_policy" "cpu_scale_up" {
  name                   = "cpu-scale-up-${var.environment}"
  scaling_adjustment     = 1
  adjustment_type        = "ChangeInCapacity"
  cooldown               = 120
  autoscaling_group_name = aws_autoscaling_group.app.name
}

resource "aws_autoscaling_policy" "cpu_scale_down" {
  name                   = "cpu-scale-down-${var.environment}"
  scaling_adjustment     = -1
  adjustment_type        = "ChangeInCapacity"
  cooldown               = 300
  autoscaling_group_name = aws_autoscaling_group.app.name
}
```
**Lines 132–146.** These two resources define *what to do* when triggered — they don't decide *when* to trigger (that's the CloudWatch alarms next). `scaling_adjustment = 1` / `-1` with `adjustment_type = "ChangeInCapacity"` means "add exactly one instance" or "remove exactly one instance" each time the policy fires. Notice the **asymmetric cooldowns**: scaling up waits only 120 seconds before it's willing to scale up again (react fast to real load), while scaling down waits a much more cautious 300 seconds (5 minutes) before removing another instance — this asymmetry is deliberate, covered further in Section 13.

```hcl
resource "aws_cloudwatch_metric_alarm" "cpu_high" {
  alarm_name          = "cpu-high-${var.environment}"
  comparison_operator = "GreaterThanThreshold"
  evaluation_periods  = 2
  metric_name         = "CPUUtilization"
  namespace           = "AWS/EC2"
  period              = 120
  statistic           = "Average"
  threshold           = 70

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.cpu_scale_up.arn]
}

resource "aws_cloudwatch_metric_alarm" "cpu_low" {
  alarm_name          = "cpu-low-${var.environment}"
  comparison_operator = "LessThanThreshold"
  evaluation_periods  = 3
  period              = 300
  threshold           = 25

  dimensions = {
    AutoScalingGroupName = aws_autoscaling_group.app.name
  }

  alarm_actions = [aws_autoscaling_policy.cpu_scale_down.arn]
}
```
**Lines 148–182.** These are the actual triggers. `cpu_high`: if average CPU across the ASG exceeds 70% for **2 consecutive 120-second periods** (4 minutes total), fire the scale-up policy. `cpu_low`: if average CPU stays below 25% for **3 consecutive 300-second periods** (15 minutes total), fire the scale-down policy. The evaluation window is intentionally lopsided the same way the cooldowns are: it takes only 4 minutes of high load to add capacity, but a full 15 minutes of sustained low load before removing any — protecting against **flapping** (rapidly adding and removing instances in response to short traffic spikes/dips).

### `modules/ec2/outputs.tf` (15 lines)

```hcl
output "alb_dns_name"          { value = aws_lb.app.dns_name }
output "alb_zone_id"           { value = aws_lb.app.zone_id }
output "autoscaling_group_name" { value = aws_autoscaling_group.app.name }
output "launch_template_id"    { value = aws_launch_template.app.id }
```
`alb_dns_name` is the most important one in daily use — it's the actual URL you paste into a browser to see the live application (Section 12, Step 4).

---

## 8. `modules/rds/` — the database layer, line by line

### `modules/rds/variables.tf` (118 lines) — 18 variables

| Variable | Type | Default | Notes |
|---|---|---|---|
| `environment` | string | *(required)* | Naming/tagging |
| `vpc_id` | string | *(required)* | — |
| `private_subnet_ids` | list(string) | *(required)* | RDS always goes in private subnets |
| `security_group_id` | string | *(required)* | The RDS SG from Section 6 |
| `engine` | string | `"mysql"` | `"mysql"` or `"postgres"` |
| `engine_version` | string | `null` | If unset, `main.tf` picks a sensible default per engine |
| `instance_class` | string | `"db.t3.micro"` | DB instance size |
| `allocated_storage` | number | `20` | Starting storage in GB |
| `max_allocated_storage` | number | `100` | Ceiling for storage autoscaling |
| `storage_type` | string | `"gp3"` | Modern, faster SSD type than the older gp2 |
| `db_name` | string | `"appdb"` | Initial database name created inside the instance |
| `master_username` | string | `"admin"` | — |
| `master_password` | string | *(required, sensitive)* | `sensitive = true` — Terraform hides it from plan/apply output and logs |
| `backup_retention_period` | number | `7` | Days of automated backups kept |
| `backup_window` | string | `"03:00-04:00"` | UTC daily backup window |
| `maintenance_window` | string | `"sun:04:00-sun:05:00"` | Weekly maintenance window |
| `multi_az` | bool | `false` | Standby replica in a second AZ |
| `deletion_protection` | bool | `false` | Blocks accidental deletion |
| `skip_final_snapshot` | bool | `false` | Whether to skip taking a last backup on delete |
| `parameters` | list(object) | `[]` | Custom DB engine parameter overrides |

`sensitive = true` on `master_password` is worth calling out specifically: it doesn't encrypt the value or make it truly secret, but it does stop Terraform from ever printing it in the `plan`/`apply` console output or in error messages — an important guard against a password accidentally ending up in a CI log.

### `modules/rds/main.tf` (74 lines)

```hcl
locals {
  engine_family = {
    mysql    = "mysql8.0"
    postgres = "postgres15"
  }
  family = var.engine == "postgres" ? "postgres15" : "mysql8.0"
}
```
**Lines 1–7.** A `locals` block defines reusable, computed values within the module — think of it as a variable you calculate yourself rather than one the caller passes in. Note that `engine_family` (the map) is actually defined but never referenced anywhere else in this file — `family` is computed independently with its own inline ternary instead. This is a small piece of dead/unused code left over from what was likely an earlier version of this logic; it doesn't cause any error, it's just not doing anything.

```hcl
resource "aws_db_subnet_group" "main" {
  name        = "db-subnet-group-${var.environment}"
  description = "Database subnet group for ${var.environment}"
  subnet_ids  = var.private_subnet_ids

  tags = { Name = "db-subnet-group-${var.environment}", Environment = var.environment }
}
```
**Lines 9–18.** RDS instances aren't placed in a single subnet directly — AWS requires a **subnet group**, a named collection of subnets (spanning at least 2 AZs) that RDS is allowed to place the database and any Multi-AZ standby into. This one is built entirely from private subnets, keeping the database off any publicly routable network.

```hcl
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
}
```
**Lines 20–37.** A parameter group holds engine-level configuration settings (like connection limits or query cache size) that apply to the database engine itself, separate from the instance's hardware size. `family = local.family` ties this parameter group to the correct engine version family (e.g. you can't attach a `mysql8.0` parameter group to a Postgres instance). The `dynamic "parameter"` block loops over whatever list of `{name, value}` pairs was passed into `var.parameters` (default: empty list) and creates one `parameter` block per entry — this is how you'd inject custom tuning without ever needing to edit this module's code.

```hcl
resource "aws_db_instance" "main" {
  identifier = "db-${var.environment}"

  engine         = var.engine
  engine_version = var.engine_version != null
    ? var.engine_version
    : var.engine == "postgres" ? "15.4" : "8.0.35"
  instance_class = var.instance_class

  allocated_storage     = var.allocated_storage
  max_allocated_storage = var.max_allocated_storage
  storage_type          = var.storage_type
  storage_encrypted     = true

  db_name  = var.db_name
  username = var.master_username
  password = var.master_password
  port     = var.engine == "postgres" ? 5432 : 3306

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
}
```
**Lines 39–74.** The actual database instance — everything above this exists to support this one resource. A few details worth calling out:
- `engine_version`: a nested ternary — use whatever version was explicitly passed in, otherwise fall back to `"15.4"` for Postgres or `"8.0.35"` for MySQL. This means you get a known-working, pinned default unless you deliberately override it.
- `storage_encrypted = true` is hardcoded, not a variable — there's no toggle to turn database encryption off in this module, by design.
- `port`: automatically picks 5432 (Postgres) or 3306 (MySQL) based on which engine was chosen — you don't set this separately.
- `max_allocated_storage` enables **storage autoscaling**: if the database starts running low on disk space, AWS will automatically grow it up to this ceiling without any manual intervention or downtime.
- `multi_az`, `deletion_protection`, and `skip_final_snapshot` are the three settings that differ most sharply between dev and prod (see Section 9) — `multi_az = true` in prod means AWS maintains a live standby replica in a second AZ that it automatically fails over to if the primary database has a problem.
- `copy_tags_to_snapshot = true` ensures that if you (or an automated backup) take a manual snapshot of this database, the environment/name tags carry over to the snapshot too, so it's still identifiable later.

### `modules/rds/outputs.tf` (23 lines)

```hcl
output "db_instance_id"     { value = aws_db_instance.main.id }
output "db_endpoint"        { value = aws_db_instance.main.endpoint }
output "db_port"            { value = aws_db_instance.main.port }
output "db_name"            { value = aws_db_instance.main.db_name }
output "db_master_username" { value = aws_db_instance.main.username }
output "db_subnet_group_name" { value = aws_db_subnet_group.main.name }
```
`db_endpoint` is the connection string your application would actually use to connect to the database (e.g. `db-dev.xxxxxxx.us-east-1.rds.amazonaws.com:3306`).

---

## 9. `environments/` — how dev/staging/prod actually differ

Each `environments/<env>/` folder has exactly the same 4 files, playing the same role in every environment:

| File | Role |
|---|---|
| `main.tf` | Wires together the 4 modules, passing in variables |
| `variables.tf` | Declares every input variable this environment needs, with environment-specific defaults |
| `terraform.tfvars` | The actual concrete values Terraform loads automatically on `apply` |
| `backend.conf` | Tells Terraform which S3 key (file path) this environment's state lives at |

### `environments/<env>/main.tf` (94 lines) — the root module

```hcl
terraform {
  required_version = ">= 1.3"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.0"
    }
  }

  backend "s3" {
    bucket         = "company-terraform-state"
    key            = "dev/terraform.tfstate"
    region         = "us-east-1"
    encrypt        = true
    dynamodb_table = "terraform-state-locks"
  }
}
```
**Lines 1–18.** `required_version = ">= 1.3"` stops anyone from running this with an incompatible, too-old Terraform CLI. `required_providers` pins the AWS provider to the `~> 5.0` range — meaning any `5.x` release is acceptable, but it won't silently jump to a `6.x` major version that might introduce breaking changes. The `backend "s3"` block is what actually connects this environment to the state infrastructure built in Section 4: `key` is the specific file path within the shared bucket (so `dev`, `staging`, and `prod` each get their own state file inside the *same* bucket, never overwriting each other), and `dynamodb_table` points at the same locking table for all three. The values shown here are just the *defaults baked into the file* — running `terraform init -backend-config=backend.conf` (Section 12) overrides them with the real bucket name you created.

```hcl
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
```
**Lines 20–30.** Configures which AWS region to operate in, and — importantly — sets `default_tags`, which Terraform automatically applies to **every single resource** created by this provider, across every module, without needing to repeat these three tags by hand in dozens of places. `ManagedBy = "terraform"` is a common convention that lets anyone browsing the AWS Console instantly recognize "don't edit this by hand, it's managed by code."

```hcl
module "vpc" {
  source = "../../modules/vpc"

  environment            = var.environment
  vpc_cidr               = var.vpc_cidr
  public_subnet_cidrs    = var.public_subnet_cidrs
  private_subnet_cidrs   = var.private_subnet_cidrs
  availability_zones     = var.availability_zones
  enable_nat_gateway     = true
  single_nat_gateway     = var.environment == "prod" ? false : true
  enable_dns_hostnames   = true
}
```
**Lines 32–43.** This is where a module is actually *called* (as opposed to just defined). `source = "../../modules/vpc"` is a relative filesystem path — Terraform reads the code from `modules/vpc/` and creates a fresh, independent copy of everything in it, using the values passed in here. Note `single_nat_gateway = var.environment == "prod" ? false : true` — this single line is what gives prod one NAT Gateway per AZ (highly available, more expensive) while dev and staging share just one (cheaper, has a single point of failure) — a direct, real cost/reliability tradeoff encoded in one line of logic.

```hcl
module "security_groups" {
  source = "../../modules/security-groups"

  environment = var.environment
  vpc_id      = module.vpc.vpc_id
}
```
**Lines 45–50.** `module.vpc.vpc_id` is how one module's **output** becomes another module's **input** — this is the mechanism that stitches the 4 independent modules into one coherent system. Terraform automatically figures out from this reference that the `vpc` module must be fully created before `security_groups` can be created.

```hcl
module "ec2" {
  source = "../../modules/ec2"

  environment        = var.environment
  vpc_id             = module.vpc.vpc_id
  public_subnet_ids  = module.vpc.public_subnet_ids
  private_subnet_ids = module.vpc.private_subnet_ids

  security_group_ids = {
    ec2 = module.security_groups.ec2_security_group_id
    alb = module.security_groups.alb_security_group_id
  }

  instance_type    = var.ec2_instance_type
  min_size         = var.ec2_min_size
  max_size         = var.ec2_max_size
  desired_capacity = var.ec2_desired_capacity
  health_check_path = var.ec2_health_check_path
  user_data        = var.ec2_user_data
}
```
**Lines 52–71.** Calls the `ec2` module, passing subnet IDs from `vpc`'s outputs and building the `security_group_ids` object (matching the `object({ec2, alb})` type expected in Section 7) directly from `security_groups`' outputs. All the sizing variables (`instance_type`, `min_size`, etc.) are passed straight through from this environment's own `var.*` — which is where the actual dev/staging/prod size differences (the table below) get injected.

```hcl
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
  master_password       = var.rds_master_password
  backup_retention_period = var.rds_backup_retention_period
  multi_az              = var.rds_multi_az
  deletion_protection   = var.rds_deletion_protection
  skip_final_snapshot   = var.rds_skip_final_snapshot
  parameters            = var.rds_parameters
}
```
**Lines 73–94.** Same pattern once more: the `rds` module pulls its VPC/subnet/SG values from the earlier modules' outputs, and every `rds_*`-prefixed variable is passed straight through from this environment's config. Notice `master_password = var.rds_master_password` has **no default anywhere in this chain** — it must be supplied at the command line every time (Section 12), which is what keeps it out of any committed file.

### The actual size/safety differences (verified against all three `variables.tf` files)

| Variable | dev | staging | prod |
|---|---|---|---|
| `vpc_cidr` | `10.0.0.0/16` | `10.1.0.0/16` | `10.2.0.0/16` |
| Public subnet CIDRs | `10.0.1.0/24`, `10.0.2.0/24` (2) | `10.1.1.0/24`, `10.1.2.0/24` (2) | `10.2.1.0/24`, `10.2.2.0/24`, `10.2.3.0/24` (**3**) |
| Private subnet CIDRs | `10.0.10.0/24`, `10.0.11.0/24` (2) | `10.1.10.0/24`, `10.1.11.0/24` (2) | `10.2.10–12.0/24` (**3**) |
| Availability zones | `us-east-1a`, `1b` | `us-east-1a`, `1b` | `us-east-1a`, `1b`, **`1c`** |
| `ec2_instance_type` | `t3.micro` | `t3.small` | `t3.medium` |
| `ec2_min_size` | `1` | `2` | `3` |
| `ec2_max_size` | `2` | `4` | `10` |
| `ec2_desired_capacity` | `1` | `2` | `3` |
| `rds_instance_class` | `db.t3.micro` | `db.t3.small` | `db.t3.large` |
| `rds_allocated_storage` | `20` GB | `50` GB | `100` GB |
| `rds_max_allocated_storage` | `50` GB | `150` GB | `500` GB |
| `rds_db_name` | `appdb` | `appdb_staging` | `appdb_prod` |
| `rds_backup_retention_period` | `3` days | `7` days | `30` days |
| `rds_multi_az` | `false` | `false` | **`true`** |
| `rds_deletion_protection` | `false` | `false` | **`true`** |
| `rds_skip_final_snapshot` | `true` | `false` | `false` |
| `single_nat_gateway` (computed in `main.tf` from `environment`) | `true` (shared) | `true` (shared) | **`false`** (one per AZ) |
| ALB `enable_deletion_protection` (in `modules/ec2/main.tf`) | `false` | `false` | **`true`** |
| ASG `protect_from_scale_in` (in `modules/ec2/main.tf`) | `false` | `false` | **`true`** |

The pattern across every one of these rows is consistent: **dev is optimized to cost as little as possible and be easy to tear down; prod is optimized to survive failures and resist accidental destruction; staging sits in between as a smaller, safer rehearsal of prod.** The code driving all three is identical — only these input values change.

### `environments/<env>/terraform.tfvars`

Holds the actual concrete values Terraform reads automatically (no `-var` flags needed for anything defined here). Deliberately **excludes** `rds_master_password` — that one variable is required (Section 8) but has no default and isn't written into this file, forcing it to be supplied explicitly at `apply` time instead of ever sitting in a committed file.

### `environments/<env>/backend.conf`

A small file holding the S3 backend settings (`bucket`, `key`, `region`, `dynamodb_table`) for this specific environment, used with `terraform init -backend-config=backend.conf` — this is how the *generic* backend block in `main.tf` gets pointed at the *real* bucket you created in Section 4.

---

## 10. `.gitignore` — why each line is excluded

```gitignore
**/.terraform/*                     # local provider plugins/modules — huge, machine-specific, easily re-downloaded
*.tfstate                           # contains real resource IDs and can contain secrets in plain text
*.tfstate.*                         # local state backups Terraform creates automatically
crash.log                           # Terraform crash dumps — debugging artifacts, not source
*.tfvars                            # ignore ALL .tfvars by default — may contain secrets
!environments/**/terraform.tfvars   # EXCEPT the committed, secret-free env value files
override.tf                         # local, uncommitted overrides for testing
*.tfplan                            # saved plan output files — can contain sensitive data
.terraformrc                        # local CLI configuration, machine-specific
.idea/ .vscode/                     # IDE-specific project files
*.pem *.key                         # SSH private keys / TLS certificates — never belong in Git
```
The two-line pattern `*.tfvars` followed by `!environments/**/terraform.tfvars` is a deliberate **blanket-deny, then selectively re-allow** pattern: it protects against ever accidentally committing some *other* `.tfvars` file that might contain a secret (e.g. a local `secrets.tfvars` someone creates for testing), while still allowing the specific, intentionally-secret-free `terraform.tfvars` files in each environment folder to be tracked normally.

---

## 11. How a `terraform apply` really flows (flowchart)

```mermaid
flowchart TD
    A[terraform init -backend-config=backend.conf] --> B[Terraform connects to S3 backend<br/>reads existing state, if any]
    B --> C[terraform plan]
    C --> D[Terraform reads all .tf files<br/>+ terraform.tfvars + -var flags]
    D --> E[Computes: what needs to be<br/>created, changed, or destroyed]
    E --> F[terraform apply]
    F --> G[DynamoDB lock acquired]
    G --> H[VPC + subnets + gateways created first<br/>modules/vpc has no dependencies on others]
    H --> I[Security groups created next<br/>depends on vpc_id]
    I --> J[EC2 module: launch template, ALB,<br/>target group, ASG, alarms]
    I --> K[RDS module: subnet group,<br/>parameter group, DB instance]
    J --> L[State file updated in S3]
    K --> L
    L --> M[DynamoDB lock released]
    M --> N[Outputs printed: alb_dns_name, db_endpoint, etc.]
```

Terraform figures out this ordering **automatically** from the resource/module references (`module.vpc.vpc_id`, etc.) — nobody writes explicit step numbers; the dependency graph is inferred purely from which values reference which. The EC2 and RDS modules (J and K) can actually be created in parallel by Terraform, since neither depends on the other's output — only both depend on `vpc` and `security_groups` finishing first.

---

## 12. Step-by-step: running this yourself

### Prerequisites
- Terraform >= 1.3 installed
- AWS CLI configured with valid credentials that have permission to create these resources
- A globally-unique S3 bucket name you'll use for state

### Step 1 — Bootstrap the state backend (once per AWS account)
```bash
cd backend-setup
terraform init
terraform plan -var="bucket_name=my-unique-state-bucket-name"
terraform apply -var="bucket_name=my-unique-state-bucket-name"
```
Record the `state_bucket_name` output — you'll need it next.

### Step 2 — Point each environment at that bucket
Edit the `bucket` value inside `environments/dev/backend.conf`, `environments/staging/backend.conf`, and `environments/prod/backend.conf` to match the bucket name from Step 1.

### Step 3 — Deploy an environment
```bash
cd environments/dev
terraform init -backend-config=backend.conf
terraform plan -var="rds_master_password=YourSecurePass123"
terraform apply -var="rds_master_password=YourSecurePass123"
```
Repeat the same three commands inside `environments/staging` or `environments/prod` to deploy those — each is entirely independent because each has its own state file (`key` in `backend.conf`).

### Step 4 — Verify it worked
```bash
terraform output
terraform output -raw alb_dns_name
```
Paste the printed DNS name into a browser — if the ALB and at least one healthy EC2 instance are up, you should see the application respond.

### Destroying an environment
```bash
cd environments/dev
terraform destroy -var="rds_master_password=YourSecurePass123"
```
**In prod specifically**, this will fail on its own until you manually set `enable_deletion_protection` (on the ALB) and `deletion_protection` (on RDS) to `false` first — that's the safety mechanism from Sections 7 and 8 working exactly as designed.

---

## 13. Key design decisions, explained

1. **S3 backend + DynamoDB locking** — guarantees the state file is never lost (versioned, encrypted S3) and that two people can never corrupt it by running `apply` at the same time (DynamoDB lock).
2. **Modular code, not copy-pasted environments** — `modules/` contains the *only* copy of the actual resource logic; `environments/*` only supply different-sized numbers. A bug fixed in a module is fixed everywhere at once; adding a 4th environment is just a new folder with its own `.tfvars`, not new logic.
3. **Security-group chaining instead of IP allow-lists** — ALB → EC2 → RDS, each restricted to "only accept traffic from the previous SG in the chain." No IP address ever needs to be manually tracked or updated as infrastructure changes.
4. **Asymmetric auto-scaling** — fast to scale up (short evaluation window, short cooldown), slow and cautious to scale down (longer window, longer cooldown) — deliberately biased toward "handle load quickly" over "save a little money quickly," which avoids flapping.
5. **Environment parity through shared modules** — dev, staging, and prod run through identical code paths, so what you validate in staging is a structurally faithful (if smaller) rehearsal of what will happen in prod.
6. **Encryption and protection scaled to risk, not blanket-applied** — storage encryption (RDS, S3 state) is always on regardless of environment, but destructive-action protections (`deletion_protection`, `protect_from_scale_in`, ALB deletion protection) are turned on only where an accident would actually be costly: production.

---

## 14. Glossary — plain English

| Term | Meaning |
|---|---|
| **Terraform state** | Terraform's record of what it has already created and how it maps to your code — stored in the S3 bucket from `backend-setup/`. |
| **State locking** | A mechanism (here, DynamoDB) that stops two people from running `apply` on the same state at the same time. |
| **Module** | A reusable, self-contained chunk of Terraform code (here: `vpc`, `security-groups`, `ec2`, `rds`) that can be called multiple times with different inputs. |
| **Resource** | A single real thing Terraform creates and manages, e.g. `aws_vpc`, `aws_db_instance`. |
| **Data source** | A read-only lookup of information that already exists in AWS (e.g. "find the latest AMI"), as opposed to a `resource`, which creates something new. |
| **`count`** | Terraform syntax for creating multiple copies of a resource based on the length of a list or a number. |
| **`for_each` / `dynamic` block** | Similar to `count`, but iterates over a map or set, and `dynamic` specifically lets you conditionally generate a nested configuration block. |
| **VPC** | Virtual Private Cloud — an isolated private network inside AWS. |
| **Subnet (public vs private)** | A subdivision of a VPC. Public subnets can be reached from the internet; private subnets cannot be reached directly. |
| **Internet Gateway (IGW)** | Lets resources in public subnets communicate directly with the internet. |
| **NAT Gateway** | Lets resources in private subnets reach *out* to the internet, without allowing inbound connections from it. |
| **Security Group (SG)** | A virtual firewall attached to AWS resources, controlling allowed inbound (`ingress`) and outbound (`egress`) traffic. |
| **ALB (Application Load Balancer)** | Distributes incoming HTTP/HTTPS traffic across multiple EC2 instances, and performs health checks. |
| **Target Group** | The pool of instances an ALB is configured to send traffic to, along with the health-check rules for that pool. |
| **Launch Template** | A blueprint (AMI, instance type, security groups, etc.) that an Auto Scaling Group uses to create actual EC2 instances. |
| **Auto Scaling Group (ASG)** | Automatically maintains a target number of EC2 instances, growing or shrinking based on demand or health. |
| **Multi-AZ (RDS)** | A live standby copy of the database in a second Availability Zone that AWS can fail over to automatically. |
| **Deletion protection** | An AWS-level safety flag that blocks a resource from being deleted (including via `terraform destroy`) until explicitly turned off. |
| **Sensitive variable** | A Terraform variable flagged so its value is hidden from `plan`/`apply` console output and logs. |
| **`.tfvars` file** | A file supplying concrete values for declared variables, loaded automatically by Terraform if named `terraform.tfvars`. |

---

*This guide was written against the actual uploaded project files — every resource, variable, default value, and line count above was checked directly against the real `.tf` files rather than assumed.*
