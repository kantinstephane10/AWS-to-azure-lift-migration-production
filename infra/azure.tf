variable "sql_password" {
  type      = string
  sensitive = true
}
variable "backends" {
  type    = list(string)
  default = []
  validation {
    condition     = length(var.backends) == 0 || (length(distinct(var.backends)) == 2 && length(var.backends) == 2 && alltrue([for ip in var.backends : can(regex("^10[.]20[.]11[.][0-9]+$", ip)) && can(cidrhost("${ip}/32", 0))]))
    error_message = "Supply two distinct private migrated addresses or none."
  }
}
resource "azurerm_resource_group" "target" {
  name     = "rg-${var.prefix}"
  location = "eastus2"
}
locals {
  base    = azurerm_resource_group.target
  subnets = { gateway = "1.0/24", web = "11.0/24", sql = "21.0/24", AzureBastionSubnet = "41.0/26", management = "61.0/24" }
}
resource "azurerm_virtual_network" "target" {
  name                = "vnet-prod"
  resource_group_name = local.base.name
  location            = local.base.location
  address_space       = ["10.20.0.0/16"]
}
resource "azurerm_subnet" "target" {
  for_each                        = local.subnets
  name                            = each.key
  resource_group_name             = local.base.name
  virtual_network_name            = azurerm_virtual_network.target.name
  address_prefixes                = ["10.20.${each.value}"]
  default_outbound_access_enabled = !contains(["web", "management"], each.key)
  dynamic "delegation" {
    for_each = each.key == "sql" ? [1] : []
    content {
      name = "sql-mi"
      service_delegation {
        name    = "Microsoft.Sql/managedInstances"
        actions = ["Microsoft.Network/virtualNetworks/subnets/join/action", "Microsoft.Network/virtualNetworks/subnets/prepareNetworkPolicies/action", "Microsoft.Network/virtualNetworks/subnets/unprepareNetworkPolicies/action"]
      }
    }
  }
}
resource "azurerm_public_ip" "edge" {
  for_each            = toset(["gateway", "bastion", "nat"])
  name                = "pip-${each.key}"
  resource_group_name = local.base.name
  location            = local.base.location
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = each.key == "gateway" ? ["1", "2", "3"] : null
}
resource "azurerm_nat_gateway" "out" {
  name                = "nat-prod"
  resource_group_name = local.base.name
  location            = local.base.location
}
resource "azurerm_nat_gateway_public_ip_association" "ip" {
  nat_gateway_id       = azurerm_nat_gateway.out.id
  public_ip_address_id = azurerm_public_ip.edge["nat"].id
}
resource "azurerm_subnet_nat_gateway_association" "out" {
  for_each       = toset(["web", "management"])
  subnet_id      = azurerm_subnet.target[each.key].id
  nat_gateway_id = azurerm_nat_gateway.out.id
}
resource "azurerm_bastion_host" "admin" {
  name                = "bas-prod"
  resource_group_name = local.base.name
  location            = local.base.location
  sku                 = "Standard"
  ip_configuration {
    name                 = "admin"
    subnet_id            = azurerm_subnet.target["AzureBastionSubnet"].id
    public_ip_address_id = azurerm_public_ip.edge["bastion"].id
  }
}
resource "azurerm_network_security_group" "tier" {
  for_each            = toset(["web", "sql", "management"])
  name                = "nsg-${each.key}"
  resource_group_name = local.base.name
  location            = local.base.location
}
resource "azurerm_network_security_rule" "allow" {
  for_each                    = { iis = ["web", "10.20.1.0/24", "8081-8083", 100], admin = ["web", "10.20.41.0/26", "3389", 110], mgmt = ["management", "10.20.41.0/26", "3389", 100], db = ["sql", "10.20.11.0/24", "1433", 300], ssms = ["sql", "10.20.61.0/24", "1433", 310], deny = ["web", "*", "*", 4000], denyadmin = ["management", "*", "*", 4000] }
  name                        = each.key
  resource_group_name         = local.base.name
  network_security_group_name = azurerm_network_security_group.tier[each.value[0]].name
  direction                   = "Inbound"
  access                      = startswith(each.key, "deny") ? "Deny" : "Allow"
  protocol                    = startswith(each.key, "deny") ? "*" : "Tcp"
  source_address_prefix       = each.value[1]
  source_port_range           = "*"
  destination_address_prefix  = "*"
  destination_port_range      = each.value[2]
  priority                    = each.value[3]
}
resource "azurerm_subnet_network_security_group_association" "tier" {
  for_each                  = azurerm_network_security_group.tier
  subnet_id                 = azurerm_subnet.target[each.key].id
  network_security_group_id = each.value.id
}
resource "azurerm_route_table" "sql" {
  name                = "rt-sql"
  resource_group_name = local.base.name
  location            = local.base.location
}
resource "azurerm_subnet_route_table_association" "sql" {
  subnet_id      = azurerm_subnet.target["sql"].id
  route_table_id = azurerm_route_table.sql.id
}
resource "azurerm_mssql_managed_instance" "sql" {
  name                         = "${var.prefix}-mi"
  resource_group_name          = local.base.name
  location                     = local.base.location
  subnet_id                    = azurerm_subnet.target["sql"].id
  administrator_login          = "sqladmin"
  administrator_login_password = var.sql_password
  license_type                 = "LicenseIncluded"
  sku_name                     = "GP_Gen5"
  vcores                       = 4
  storage_size_in_gb           = 128
  public_data_endpoint_enabled = false
  proxy_override               = "Proxy"
  depends_on                   = [azurerm_subnet_route_table_association.sql, azurerm_subnet_network_security_group_association.tier, azurerm_network_security_rule.allow]
  lifecycle { prevent_destroy = true }
}
resource "azurerm_application_gateway" "edge" {
  name                = "agw-prod"
  resource_group_name = local.base.name
  location            = local.base.location
  zones               = ["1", "2", "3"]
  sku {
    name = "WAF_v2"
    tier = "WAF_v2"
  }
  autoscale_configuration {
    min_capacity = 2
    max_capacity = 5
  }
  waf_configuration {
    enabled          = true
    firewall_mode    = "Prevention"
    rule_set_version = "3.2"
  }
  gateway_ip_configuration {
    name      = "gw"
    subnet_id = azurerm_subnet.target["gateway"].id
  }
  frontend_ip_configuration {
    name                 = "public"
    public_ip_address_id = azurerm_public_ip.edge["gateway"].id
  }
  frontend_port {
    name = "http"
    port = 80
  }
  backend_address_pool {
    name         = "private"
    ip_addresses = var.backends
  }
  dynamic "probe" {
    for_each = local.apps
    content {
      name                = probe.key
      host                = "127.0.0.1"
      protocol            = "Http"
      path                = "/${probe.key}/health.html"
      interval            = 30
      timeout             = 10
      unhealthy_threshold = 3
      match { status_code = ["200"] }
    }
  }
  dynamic "backend_http_settings" {
    for_each = local.apps
    content {
      name                  = backend_http_settings.key
      probe_name            = backend_http_settings.key
      port                  = backend_http_settings.value
      protocol              = "Http"
      cookie_based_affinity = "Disabled"
      request_timeout       = 30
    }
  }
  http_listener {
    name                           = "http"
    protocol                       = "Http"
    frontend_ip_configuration_name = "public"
    frontend_port_name             = "http"
  }
  request_routing_rule {
    name               = "apps"
    priority           = 100
    rule_type          = "PathBasedRouting"
    http_listener_name = "http"
    url_path_map_name  = "apps"
  }
  url_path_map {
    name                               = "apps"
    default_backend_address_pool_name  = "private"
    default_backend_http_settings_name = "app1"
    dynamic "path_rule" {
      for_each = local.apps
      content {
        name                       = path_rule.key
        paths                      = ["/${path_rule.key}", "/${path_rule.key}/*"]
        backend_address_pool_name  = "private"
        backend_http_settings_name = path_rule.key
      }
    }
  }
}
output "gateway" { value = azurerm_public_ip.edge["gateway"].ip_address }
output "azure_app_urls" {
  value = { for name, port in local.apps : name => "http://${azurerm_public_ip.edge["gateway"].ip_address}/${name}/" }
}
output "azure_backends_registered" {
  value = length(var.backends) == 2
}
