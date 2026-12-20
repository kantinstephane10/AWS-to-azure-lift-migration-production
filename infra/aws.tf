variable "key_name" { type = string }
variable "ami" { type = string }
variable "prefix" { type = string }
variable "appliances" {
  type    = bool
  default = false
}
locals {
  apps  = { app1 = 8081, app2 = 8082, app3 = 8083 }
  nets  = { public0 = 1, public1 = 2, web0 = 11, web1 = 12, db0 = 21, db1 = 22, migration0 = 31 }
  zones = ["us-east-1a", "us-east-1b"]
}
resource "aws_vpc" "source" {
  cidr_block           = "10.10.0.0/16"
  enable_dns_hostnames = true
  tags                 = { Name = "vpc-prod-web" }
}
resource "aws_subnet" "source" {
  for_each                = local.nets
  vpc_id                  = aws_vpc.source.id
  availability_zone       = local.zones[tonumber(substr(each.key, -1, 1))]
  cidr_block              = cidrsubnet(aws_vpc.source.cidr_block, 8, each.value)
  map_public_ip_on_launch = false
  tags                    = { Name = each.key }
}
resource "aws_internet_gateway" "edge" { vpc_id = aws_vpc.source.id }
resource "aws_eip" "nat" {
  count  = 2
  domain = "vpc"
}
resource "aws_nat_gateway" "edge" {
  count         = 2
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.source["public${count.index}"].id
  depends_on    = [aws_internet_gateway.edge]
}
resource "aws_route_table" "rt" {
  for_each = toset(["public", "web0", "web1", "db"])
  vpc_id   = aws_vpc.source.id
  tags     = { Name = each.key }
}
resource "aws_route" "public" {
  route_table_id         = aws_route_table.rt["public"].id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id             = aws_internet_gateway.edge.id
}
resource "aws_route" "private" {
  count                  = 2
  route_table_id         = aws_route_table.rt["web${count.index}"].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id         = aws_nat_gateway.edge[count.index].id
}
resource "aws_route_table_association" "net" {
  for_each       = local.nets
  subnet_id      = aws_subnet.source[each.key].id
  route_table_id = aws_route_table.rt[each.value < 10 ? "public" : each.value > 20 && each.value < 30 ? "db" : each.value == 31 ? "web0" : each.key].id
}
resource "aws_security_group" "sg" {
  for_each = toset(["alb", "web", "db", "replica", "discovery"])
  name     = "${var.prefix}-${each.key}"
  vpc_id   = aws_vpc.source.id
}
resource "aws_vpc_security_group_egress_rule" "out" {
  for_each          = toset(["web", "replica", "discovery"])
  security_group_id = aws_security_group.sg[each.key].id
  ip_protocol       = "-1"
  cidr_ipv4         = "0.0.0.0/0"
}
resource "aws_vpc_security_group_ingress_rule" "internet" {
  security_group_id = aws_security_group.sg["alb"].id
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}
resource "aws_vpc_security_group_egress_rule" "alb" {
  security_group_id            = aws_security_group.sg["alb"].id
  referenced_security_group_id = aws_security_group.sg["web"].id
  ip_protocol                  = "tcp"
  from_port                    = 8081
  to_port                      = 8083
}
resource "aws_vpc_security_group_ingress_rule" "internal" {
  for_each                     = merge({ iis = ["web", "alb", 8081, 8083], sql = ["db", "web", 1433, 1433] }, var.appliances ? { control = ["replica", "web", 443, 443], data = ["replica", "web", 9443, 9443], inventory = ["web", "discovery", 5985, 5985] } : {})
  security_group_id            = aws_security_group.sg[each.value[0]].id
  referenced_security_group_id = aws_security_group.sg[each.value[1]].id
  ip_protocol                  = "tcp"
  from_port                    = tonumber(each.value[2])
  to_port                      = tonumber(each.value[3])
}
resource "aws_iam_role" "ssm" {
  name               = "${var.prefix}-ssm"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }] })
}
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}
resource "aws_iam_instance_profile" "ssm" { role = aws_iam_role.ssm.name }
variable "asset_bucket" {
  type = string
  validation {
    condition     = can(regex("^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", var.asset_bucket))
    error_message = "Use a private S3 bucket name without dots in us-east-1."
  }
}
locals {
  site_manifest = trimspace(file("${path.module}/../apps/SHA256SUMS"))
  site_keys     = [for line in split("\n", local.site_manifest) : "migration/sites/${split("  ", trimspace(line))[1]}"]
  web_bootstrap = replace(replace(file("${path.module}/../apps/install.ps1"), "__HASHES__", local.site_manifest), "__ASSET_BUCKET__", var.asset_bucket)
}
resource "aws_iam_role_policy" "sites" {
  name = "read-site-archives"
  role = aws_iam_role.ssm.name
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:GetObject"
      Resource = [for key in local.site_keys : "arn:aws:s3:::${var.asset_bucket}/${key}"]
    }]
  })
}
resource "aws_instance" "windows" {
  for_each                    = merge({ web0 = "web0", web1 = "web1" }, var.appliances ? { replica = "migration0", discovery = "migration0" } : {})
  ami                         = var.ami
  key_name                    = var.key_name
  instance_type               = startswith(each.key, "web") ? "m6i.large" : "m6i.2xlarge"
  subnet_id                   = aws_subnet.source[each.value].id
  associate_public_ip_address = false
  vpc_security_group_ids      = [aws_security_group.sg[startswith(each.key, "web") ? "web" : each.key].id]
  iam_instance_profile        = startswith(each.key, "web") ? aws_iam_instance_profile.ssm.name : aws_iam_instance_profile.migration.name
  metadata_options { http_tokens = "required" }
  root_block_device {
    encrypted   = true
    volume_size = 100
    volume_type = "gp3"
  }
  dynamic "ebs_block_device" {
    for_each = each.key == "replica" ? [1] : []
    content {
      device_name = "xvdf"
      encrypted   = true
      volume_size = 600
      volume_type = "gp3"
    }
  }
  user_data  = startswith(each.key, "web") ? local.web_bootstrap : null
  tags       = { Name = "${var.prefix}-${each.key}" }
  depends_on = [aws_iam_role_policy.sites, aws_route.private, aws_route.public, aws_route_table_association.net, aws_vpc_security_group_egress_rule.out, aws_iam_role_policy_attachment.ssm, aws_iam_role_policy_attachment.migration]
}
resource "aws_db_subnet_group" "db" { subnet_ids = [for i in range(2) : aws_subnet.source["db${i}"].id] }
resource "aws_db_instance" "db" {
  identifier                  = "${var.prefix}-sql"
  engine                      = "sqlserver-se"
  license_model               = "license-included"
  instance_class              = "db.m6i.large"
  allocated_storage           = 100
  storage_type                = "gp3"
  storage_encrypted           = true
  username                    = "sqladmin"
  manage_master_user_password = true
  multi_az                    = true
  publicly_accessible         = false
  db_subnet_group_name        = aws_db_subnet_group.db.name
  vpc_security_group_ids      = [aws_security_group.sg["db"].id]
  backup_retention_period     = 7
  deletion_protection         = true
  final_snapshot_identifier   = "${var.prefix}-final"
}
resource "aws_lb" "edge" {
  subnets         = [for i in range(2) : aws_subnet.source["public${i}"].id]
  security_groups = [aws_security_group.sg["alb"].id]
  depends_on      = [aws_route.public]
}
resource "aws_lb_target_group" "site" {
  for_each = local.apps
  vpc_id   = aws_vpc.source.id
  port     = each.value
  protocol = "HTTP"
  health_check {
    protocol = "HTTP"
    path     = "/${each.key}/health.html"
    matcher  = "200"
  }
}
resource "aws_lb_target_group_attachment" "node" {
  for_each         = { for pair in setproduct(keys(local.apps), ["web0", "web1"]) : join("-", pair) => pair }
  target_group_arn = aws_lb_target_group.site[each.value[0]].arn
  target_id        = aws_instance.windows[each.value[1]].id
}
resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.edge.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.site["app1"].arn
  }
}
resource "aws_lb_listener_rule" "site" {
  for_each     = local.apps
  listener_arn = aws_lb_listener.http.arn
  priority     = each.value - 8000
  action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.site[each.key].arn
  }
  condition {
    path_pattern { values = ["/${each.key}", "/${each.key}/*"] }
  }
}
output "alb" { value = aws_lb.edge.dns_name }
output "aws_app_urls" {
  value = { for name, port in local.apps : name => "http://${aws_lb.edge.dns_name}/${name}/" }
}
output "rds" { value = aws_db_instance.db.address }
resource "aws_iam_role" "migration" {
  name               = "${var.prefix}-migration"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = "sts:AssumeRole", Principal = { Service = "ec2.amazonaws.com" } }] })
}
resource "aws_iam_role_policy_attachment" "migration" {
  role       = aws_iam_role.migration.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}
resource "aws_iam_instance_profile" "migration" { role = aws_iam_role.migration.name }
