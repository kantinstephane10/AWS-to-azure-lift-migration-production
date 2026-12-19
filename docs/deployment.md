# Deployment and rollback

## Scope and prerequisites

This root provisions a **new** environment across us-east-1 and East US 2 in one state. For existing production servers, inventory, import and reconcile every managed resource before any apply. Reject unexpected replacements. The source assumes Windows Server 2022 and RDS SQL Server. Confirm edition, engine compatibility, quotas, recovery objectives and cost before enabling both clouds. Managed Instance and two migration appliances can be expensive.

Use an existing trusted Jenkins controller with Pipeline, Git and Credentials Binding. Configure a multibranch Pipeline from this repository's Jenkinsfile. Restrict the cloud-enabled agent and job to reviewed main commits only. Never expose deployment credentials to arbitrary PR builds. Create a dedicated Linux agent labeled terraform-linux with Git, Terraform 1.11.4, Python 3.10+ without optimization and outbound HTTPS. Use short-lived AWS role credentials and an Azure workload identity with ARM_SUBSCRIPTION_ID, ARM_TENANT_ID, ARM_CLIENT_ID and the appropriate OIDC configuration. Grant scoped infrastructure permissions including role assignment for the gateway. Configure a Jenkins group migration-approvers.

Provide STATE_BUCKET for a pre-existing private, encrypted, versioned S3 state bucket in us-east-1. Permit state and lock object operations with least privilege. State contains sensitive SQL material. Block public access and restrict build logs and workspace access. Use a dedicated existing Azure RBAC Key Vault accessible to the gateway, with a versionless secret URI for a passwordless PFX certificate. Allow time for role propagation. Use an existing AWS Backup service role with EC2 backup permissions, regional EC2 key pair and Windows Server 2022 English Full Base AMI with SSM Agent, EC2Launch v2 and AWS Tools for Windows PowerShell. Verify the AMI owner. In AWS Secrets Manager use a dedicated secret containing JSON with keys pfx (base64 PFX) and password. Use the default Secrets Manager KMS key or add scoped decrypt permission. A separate appliance instance profile excludes access to the IIS certificate.

## Jenkins secret file

Create the file credential migration-inputs using HCL text (no .json extension). Replace every example locally. Never commit this file.

```hcl
prefix = "unique-lift01"
domain = "example.com"
ami = "ami-REPLACE"
key_name = "existing-key"
acm_arn = "REPLACE"
backup_role_arn = "REPLACE"
pfx_secret_arn = "REPLACE"
vault_id = "/subscriptions/REPLACE/resourceGroups/REPLACE/providers/Microsoft.KeyVault/vaults/REPLACE"
vault_certificate_uri = "https://REPLACE.vault.azure.net/secrets/tls"
sql_password = "REPLACE"
appliances = false
backends = []
migrated_vm_ids = {}
```

Choose a globally unique lowercase prefix. Confirm the certificate covers all three hostnames, includes a private key and has a trusted chain. Keep PFXs out of Git. Ensure policy permits private EC2 egress to Tooplate, SSM and Secrets Manager. Review egress restrictions and certificate rotation before production.

## Execution sequence

1. Run CHECK. It downloads all three archives twice, verifies their hashes and contents and runs formatting, provider validation and mock plans on each pass. Stop on any error. Run PLAN. Inspect billing, roles, network ranges, managed database size, zones, outbound dependencies and absence of public VM addresses. Approve APPLY only for the reviewed build. The backend pool starts empty and will return errors until populated.
2. Inspect EC2Launch logs via Fleet Manager. Check IIS bindings, certificate chain and /health.html on both instances. Require six healthy ALB registrations. From an external runner use the following test with the real domain and Terraform alb output. Repeat for app2 and app3. Configure external CNAMEs to the ALB only when ready.

```sh
curl --fail --connect-to app1.example.com:443:ALB_NAME:443 https://app1.example.com/health.html
```

3. Enable appliances in the input file and re-plan. Register discovery and replication separately using [Microsoft's AWS guide](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-aws-virtual-machines). Configure scoped guest WinRM for discovery, initialize the replication cache disk and install Mobility Service. Preserve DHCP. Use the test subnet for a rehearsal. It starts isolated. Provide temporary restricted management access and test database connectivity before testing. Do not connect cloned writers to production.
4. Prepare native SQL backup staging, IAM/option group, secure transfer, Blob storage and restore credentials separately. Rehearse [RDS export](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Using.html) and [MI restore](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/restore-sample-database-quickstart). Verify integrity, user mappings and application reads. Set up alert destinations, private management access, patch schedules and restore tests before acceptance.
5. Freeze source writes, take a final backup, restore and reconcile counts and business records. Migrate the two servers into subnet web across zones 1 and 2 without public IPs. Update the application configuration to the private MI endpoint and check guest firewall rules. Supply backends as two actual web IPs and migrated_vm_ids as a map of web01 and web02 to full VM resource IDs. Re-plan and apply to register targets and start backup protection.
6. Require six healthy gateway targets. Test each hostname with curl --fail --resolve app1.example.com:443:GATEWAY_IP https://app1.example.com/health.html and verify page content, database access, WAF logs and single-node failures. Switch external records to the gateway IP after acceptance. Keep source quiesced and recoverable.
7. Before Azure writes, isolate Azure and restore healthy AWS targets and previous external DNS if needed. After Azure writes, freeze both sides and reconcile data before reversal. Retain snapshots and state. A blanket destroy is unsafe. Plan retirement separately.

Jenkins installation, identities, certificate issuance, migration service registration, test connectivity, data movement, application SQL integration and external DNS changes remain operator-managed. This pipeline does not execute those operations.
