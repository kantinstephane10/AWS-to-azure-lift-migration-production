mock_provider "aws" {}
mock_provider "azurerm" {}
variables {
  asset_bucket    = "test-site-assets"
  prefix          = "demo-lift-123"
  key_name        = "test"
  ami             = "ami-0123456789abcdef0"
  sql_password    = "Example-Only-909!"
  backup_role_arn = "arn:aws:iam::123456789012:role/backup"
}
run "source" {
  command = plan
  assert {
    condition     = length(aws_instance.windows) == 2 && length(aws_lb_target_group_attachment.node) == 6 && !aws_db_instance.db.publicly_accessible
    error_message = "Incorrect source topology"
  }
}
run "path_routing" {
  assert {
    condition     = alltrue([for name, rule in aws_lb_listener_rule.site : rule.priority == local.apps[name] - 8000]) && length(local.site_keys) == 3
    error_message = "Verify ALB priorities and private site manifest."
  }
  command = plan
  assert {
    condition     = aws_lb_listener.http.port == 80 && aws_lb_listener.http.protocol == "HTTP" && alltrue([for name, tg in aws_lb_target_group.site : tg.protocol == "HTTP" && tg.port == local.apps[name] && tg.health_check[0].path == "/${name}/health.html"])
    error_message = "Source listener, ports or health paths do not match"
  }
  assert {
    condition     = one(azurerm_application_gateway.edge.frontend_port).port == 80 && one(azurerm_application_gateway.edge.request_routing_rule).rule_type == "PathBasedRouting" && length(one(azurerm_application_gateway.edge.url_path_map).path_rule) == 3 && alltrue([for rule in one(azurerm_application_gateway.edge.url_path_map).path_rule : contains(rule.paths, "/${rule.name}/*") && contains(rule.paths, "/${rule.name}") && rule.backend_http_settings_name == rule.name])
    error_message = "Azure gateway must map all three application paths"
  }
  assert {
    condition     = alltrue([for probe in azurerm_application_gateway.edge.probe : probe.protocol == "Http" && probe.path == "/${probe.name}/health.html"]) && alltrue([for setting in azurerm_application_gateway.edge.backend_http_settings : setting.protocol == "Http" && setting.port == local.apps[setting.name] && setting.probe_name == setting.name])
    error_message = "Azure backend settings or probes do not match"
  }
}
run "migration" {
  command = plan
  variables {
    appliances = true
    backends   = ["10.20.11.10", "10.20.11.11"]
  }
  assert {
    condition     = length(aws_instance.windows) == 4 && alltrue([for vm in aws_instance.windows : !vm.associate_public_ip_address]) && !azurerm_mssql_managed_instance.sql.public_data_endpoint_enabled
    error_message = "Check appliance count and private addressing"
  }
}
