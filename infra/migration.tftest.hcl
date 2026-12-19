mock_provider "aws" {}
mock_provider "azurerm" {}
variables {
  domain                = "example.com"
  prefix                = "demo-lift-123"
  key_name              = "test"
  ami                   = "ami-0123456789abcdef0"
  sql_password          = "Example-Only-909!"
  acm_arn               = "arn:aws:acm:us-east-1:123456789012:certificate/00000000-0000-0000-0000-000000000001"
  pfx_secret_arn        = "arn:aws:secretsmanager:us-east-1:123456789012:secret:example-abcdef"
  backup_role_arn       = "arn:aws:iam::123456789012:role/backup"
  vault_id              = "/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/demo/providers/Microsoft.KeyVault/vaults/demo"
  vault_certificate_uri = "https://demo.vault.azure.net/secrets/tls"
}
run "source" {
  command = plan
  assert {
    condition     = length(aws_instance.windows) == 2 && length(aws_lb_target_group_attachment.node) == 6 && !aws_db_instance.db.publicly_accessible
    error_message = "Incorrect source topology"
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
