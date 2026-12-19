resource "azurerm_log_analytics_workspace" "ops" {
  name                = "${var.prefix}-logs"
  resource_group_name = local.base.name
  location            = local.base.location
  sku                 = "PerGB2018"
  retention_in_days   = 30
}
resource "azurerm_monitor_diagnostic_setting" "edge" {
  name                       = "gateway"
  target_resource_id         = azurerm_application_gateway.edge.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.ops.id
  enabled_log { category = "ApplicationGatewayAccessLog" }
  enabled_log { category = "ApplicationGatewayFirewallLog" }
}
resource "azurerm_recovery_services_vault" "backup" {
  name                = "${var.prefix}-vault"
  resource_group_name = local.base.name
  location            = local.base.location
  sku                 = "Standard"
}
variable "migrated_vm_ids" {
  type    = map(string)
  default = {}
}
resource "azurerm_backup_policy_vm" "daily" {
  name                = "daily"
  resource_group_name = local.base.name
  recovery_vault_name = azurerm_recovery_services_vault.backup.name
  backup {
    frequency = "Daily"
    time      = "23:00"
  }
  retention_daily { count = 30 }
}
resource "azurerm_backup_protected_vm" "web" {
  for_each            = var.migrated_vm_ids
  resource_group_name = local.base.name
  recovery_vault_name = azurerm_recovery_services_vault.backup.name
  source_vm_id        = each.value
  backup_policy_id    = azurerm_backup_policy_vm.daily.id
}
resource "azurerm_virtual_network" "test" {
  name                = "vnet-test-migration"
  resource_group_name = local.base.name
  location            = local.base.location
  address_space       = ["10.30.0.0/16"]
}
resource "azurerm_subnet" "test" {
  name                            = "test-web"
  resource_group_name             = local.base.name
  virtual_network_name            = azurerm_virtual_network.test.name
  address_prefixes                = ["10.30.11.0/24"]
  default_outbound_access_enabled = false
}
resource "aws_cloudwatch_metric_alarm" "health" {
  for_each            = local.apps
  alarm_name          = "${var.prefix}-${each.key}-unhealthy"
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = { TargetGroup = aws_lb_target_group.site[each.key].arn_suffix, LoadBalancer = aws_lb.edge.arn_suffix }
  comparison_operator = "GreaterThanThreshold"
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 2
  threshold           = 0
}
resource "aws_backup_vault" "web" { name = "${var.prefix}-backup" }
resource "aws_backup_plan" "web" {
  name = "${var.prefix}-daily"
  rule {
    rule_name         = "daily"
    target_vault_name = aws_backup_vault.web.name
    schedule          = "cron(0 5 * * ? *)"
    lifecycle { delete_after = 30 }
  }
}
variable "backup_role_arn" { type = string }
resource "aws_backup_selection" "web" {
  name         = "iis"
  plan_id      = aws_backup_plan.web.id
  iam_role_arn = var.backup_role_arn
  resources    = [aws_instance.windows["web0"].arn, aws_instance.windows["web1"].arn]
}
resource "aws_wafv2_web_acl" "edge" {
  name  = "${var.prefix}-edge"
  scope = "REGIONAL"
  default_action {
    allow {}
  }
  rule {
    name     = "common"
    priority = 1
    override_action {
      none {}
    }
    statement {
      managed_rule_group_statement {
        name        = "AWSManagedRulesCommonRuleSet"
        vendor_name = "AWS"
      }
    }
    visibility_config {
      cloudwatch_metrics_enabled = true
      metric_name                = "common"
      sampled_requests_enabled   = true
    }
  }
  visibility_config {
    cloudwatch_metrics_enabled = true
    metric_name                = "web"
    sampled_requests_enabled   = true
  }
}
resource "aws_wafv2_web_acl_association" "edge" {
  resource_arn = aws_lb.edge.arn
  web_acl_arn  = aws_wafv2_web_acl.edge.arn
}
