# Deployment and rollback — domain-free lab

## 1. Scope and prerequisites

This root provisions a new AWS source and Azure destination in us-east-1 and East US 2 with shared remote state. For an existing environment, inventory and import state, reconcile every managed resource, and reject unintended replacements. If the previous HTTPS configuration was applied, changing EC2 user data does not guarantee Windows will rerun it; plan a controlled IIS reconfiguration and listener transition before switching traffic. The source assumes Windows Server 2022 and RDS SQL Server. Review engine compatibility, quotas, recovery objectives, budget and service costs, especially SQL MI and the optional migration appliances.

**HTTP-only static lab.** Do not send sensitive data over the app endpoints. AWS ALB port 80 and Azure Application Gateway port 80 are public. Web and migration VMs remain private, and the database endpoints remain private. In a restricted environment, limit authorized clients via an approved AWS security group and Azure WAF/NSG configuration. For a real production workload, arrange valid trusted HTTPS, access controls and application authentication before exposing it. No DNS zone, registered domain, ACM certificate, PFX or Key Vault certificate prerequisite is needed to demonstrate the lab. The cloud platforms' built-in DNS resolution remains necessary for service endpoints and the generated ALB hostname.

## GitHub Actions setup

1. Enable Actions and protect main against unreviewed changes, particularly workflow edits. No local runner is needed. Run CHECK before configuring cloud access.
2. In Settings → Environments create `planning` and `production`. Limit each to the main branch, exclude tags and configure required reviewers on production before trusting either environment. Use an independent reviewer for production. Environment protection must be configured in Settings. YAML alone cannot require reviewers.
3. Set up [AWS federation](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-aws) and [Azure federation](https://docs.github.com/en/actions/how-tos/secure-your-work/security-harden-deployments/oidc-in-azure). Use issuer `https://token.actions.githubusercontent.com`, audience `sts.amazonaws.com` for AWS and `api://AzureADTokenExchange` for Azure. Restrict each trust to the exact environment subject. For default name-based subjects use `repo:kantinstephane10/AWS-to-azure-lift-migration-production:environment:planning` or the same ending in `:production`. Verify your repository's actual subject format before configuring trust, including any immutable IDs. Never trust arbitrary branches or forks.
4. Set environment variables (Settings → Environments → respective environment) `AWS_ROLE_ARN` and `ARM_CLIENT_ID` for each environment. Give planning cloud read access plus the state, locking and plan storage permissions below. Pre-register Azure resource providers. Grant production scoped provisioning rights. Allow a six-hour session on the production AWS role. Hosted jobs have a finite runtime. For a long SQL MI operation inspect state and cloud progress after a timeout before planning again.
5. Under Settings → Secrets and variables → Actions → Variables create `STATE_BUCKET`, `ARM_TENANT_ID`, and `ARM_SUBSCRIPTION_ID` shared by both environments. Keep the same accounts and subscription for both jobs. No permanent cloud access keys are needed.

Provide STATE_BUCKET for an existing private, encrypted, versioned S3 state bucket in us-east-1. Permit state and lock object operations with least privilege. State contains sensitive SQL material. Block public access and restrict build logs/workspace. Use an existing AWS Backup service role with EC2 backup permissions, a regional EC2 key pair and Windows Server 2022 English Full Base AMI with SSM Agent and EC2Launch v2. Verify the AMI owner and permit required HTTPS egress via NAT for S3, AWS services and migration dependencies.

Give both roles scoped bucket listing, read access to `migration/prod.tfstate` and read/write/delete for its `.tflock`. Allow production to write state. Allow planning to write `migration/plans/*`, production to read plans and write apply errors, and authorized reviewers to read review files. Treat all these objects as secrets. Use bucket default encryption and expire plan objects and noncurrent plan versions after a short review window, e.g. one day. Keep that lifecycle rule off the state prefix.

### Private website archives

CHECK needs no S3 credentials. Before PLAN, create a separate private S3 bucket in us-east-1 with Block Public Access and default SSE-S3 encryption. Use a name without dots. Upload the unmodified files below under `migration/sites/` and set the GitHub repository Actions variable `ASSET_BUCKET` to the bucket name only. Do not place it in MIGRATION_INPUTS or use the Terraform state bucket.

- `2162_stackcraft.zip`
- `2164_compass.zip`
- `2165_neon_carbon.zip`

Grant both GitHub roles s3:GetObject on those three object ARNs. Provisioning needs iam:PutRolePolicy for the web instance role. Terraform grants the web role read access to only those three site objects. The Windows AMI must include AWS Tools for PowerShell with Read-S3Object. The deployment checks all ZIP hashes against apps/SHA256SUMS, archive integrity and asset references before plan and apply. IIS verifies each hash again. If an archive changes, review the new contents before intentionally updating the manifest and making a new plan. Never commit vendor archives. Reconfigure existing IIS hosts explicitly if they already booted with older user data.

## 2. Planning inputs

In Settings → Environments → planning add environment secret `SQL_PASSWORD` and environment variable `MIGRATION_INPUTS` with this JSON after replacing placeholders.

```json
{"prefix":"unique-lift01","ami":"ami-REPLACE","key_name":"existing-key","backup_role_arn":"REPLACE","appliances":false,"backends":[],"migrated_vm_ids":{}}
```

Keep the SQL password out of JSON. Choose a unique lowercase prefix. Never publish the plan, logs or state. Regenerate the plan after changing inputs, rotating credentials or switching commits.

## 3. Expected URL and routing contract

| Public path | IIS backend port | Physical site root | Custom health path |
| --- | ---: | --- | --- |
| /app1/ | 8081 | C:\WebApps\app1-site | /app1/health.html |
| /app2/ | 8082 | C:\WebApps\app2-site | /app2/health.html |
| /app3/ | 8083 | C:\WebApps\app3-site | /app3/health.html |

Within each site root, the original template is copied to the matching appN child directory. Its index.html, styles, scripts and images remain there. Neither gateway strips the prefix. The root of the gateway displays a navigation page, and the app directory serves its template. Both gateway rules match /appN and /appN/*; use the canonical trailing slash URL when browsing.

AWS: an HTTP ALB listener forwards to the two private instances on the appropriate 808x port. Azure: an HTTP listener uses one URL path map, the private backend pool and three backend settings with dedicated HTTP probes. NSGs and guest firewalls permit only the managed gateway subnet/SG sources to reach IIS. Each health file returns OK appN. No custom host headers, SSL binding or custom DNS records are required.

For implementation behavior, see [AWS listener rules](https://docs.aws.amazon.com/elasticloadbalancing/latest/application/listener-rules.html) and [Microsoft URL path routing](https://learn.microsoft.com/en-us/azure/application-gateway/url-route-overview).

## 4. Run Migration in Actions

1. Run CHECK. It checks the manifest, synthetic archive references and path mappings twice, exercises the local endpoint test harness, and runs Terraform format, validate and mock plans each pass. Stop on failure.
2. Run PLAN. Inspect billing, roles, networks, DB sizing, AZs, outbound dependencies and absence of public VM addresses. Open the private review.txt in S3 using the summary path. If approved, select Run workflow on main, choose APPLY, paste the full PLAN receipt, then approve the production job. A changed commit or checksum requires a fresh PLAN. The Azure backend pool starts empty, and Azure application URLs cannot serve traffic yet.
3. After apply, GitHub Actions tests AWS live URLs twice, with bounded retries for boot/readiness. The test checks the landing page, three health bodies, an app-specific marker and each local HTML asset. Inspect EC2Launch logs in Fleet Manager and require six healthy ALB target registrations (two per app). Check both instances independently. A live endpoint test alone does not establish both nodes are healthy.

```sh
terraform -chdir=infra output aws_app_urls
python3 tests/smoke.py "http://$(terraform -chdir=infra output -raw alb)"
```

4. Enable appliances and re-plan when ready. Register discovery and replication separately via [Microsoft's AWS migration guide](https://learn.microsoft.com/en-us/azure/migrate/tutorial-migrate-aws-virtual-machines). Configure scoped guest WinRM, initialize the replication cache disk and install Mobility Service. Preserve DHCP. Use the isolated test subnet for rehearsal, providing temporary restricted management access and test database connectivity separately. Do not connect cloned writers to production.
5. Prepare native SQL backup staging, IAM/option group, secure transfer, Blob storage and restore credentials separately. Rehearse [RDS export](https://docs.aws.amazon.com/AmazonRDS/latest/UserGuide/SQLServer.Procedural.Importing.Native.Using.html) and [MI restore](https://learn.microsoft.com/en-us/azure/azure-sql/managed-instance/restore-sample-database-quickstart). Verify integrity, user mapping and application reads. The frontend websites are static, so real SQL-backed functionality requires separate integration. Configure alert destinations, patch schedules and backup/restore tests.
6. Freeze source writes if there are any, take a final backup, restore and reconcile the data. Migrate both original Windows servers into Azure subnet web across separate zones with private IPs only. Confirm IIS folder layout and HTTP ports survived replication. Update future database-backed application settings to the private MI hostname. Supply backends as two actual Azure web private IPs and migrated_vm_ids as a map of web01 and web02 to full VM resource IDs. Review plan then apply to register targets and start backup protection.
7. GitHub Actions tests Azure live URLs twice when both backends are registered. Check six healthy gateway backend/setting combinations in the portal; test each app independently and repeat while one server is stopped at a time. If the source is quiesced, do not require its endpoint to respond after cutover.

```sh
terraform -chdir=infra output azure_app_urls
python3 tests/smoke.py "http://$(terraform -chdir=infra output -raw gateway)"
```

## 5. Cutover and rollback

There is no DNS record to modify. After successful acceptance, publish the new gateway IP and /app1/, /app2/, /app3/ links to authorized lab testers, and retire the old ALB links. Existing AWS-generated URLs do not automatically redirect to Azure. Seamless traffic switching behind an unchanged public hostname would require an independent, stable public entry endpoint.

Before Azure accepts any writes, isolate Azure and restore healthy AWS targets and their original links if needed. After Azure accepts writes, freeze both environments and reconcile/replicate the data back using an approved plan before restoring AWS. Keep source quiesced and recoverable and retain backups until acceptance. A blanket destroy is unsafe. Plan decommissioning separately.

Cloud identity setup, Azure Migrate registration, test connectivity, SQL backup/transfer/restore, application SQL integration and actual cutover remain operator-managed. This pipeline does not execute those operations. Verify the plan and test results before provisioning or representing this lab as production-ready.
