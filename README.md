# AWS to Azure | Windows application migration

Two Windows IIS hosts serve three websites behind an AWS Application Load Balancer. The Azure target uses Application Gateway WAF v2 and accepts the private addresses of the two rehosted machines after migration.

**Status — implementation under review.** Terraform 1.11.4 initialized the pinned providers. Formatting and offline archive and configuration checks passed twice. The build workspace denied provider Unix sockets. Provider validation, mock plans, Jenkins execution, cloud plans, IIS boot and live failover remain unverified. Do not apply until those checks and an environment review succeed.

## Architecture

| Layer | AWS source | Azure destination |
| --- | --- | --- |
| Network | 10.10.0.0/16, two zonal NAT gateways | 10.20.0.0/16, NAT, Bastion, separate test VNet |
| Ingress | HTTPS ALB, common WAF rules | HTTPS Application Gateway, WAF prevention |
| Compute | Two private Windows EC2 instances, Systems Manager | Private VMs created by migration, supplied to Terraform as backends |
| Data | Private multi-AZ RDS SQL Server Standard | Private SQL Managed Instance, General Purpose |
| Operations | Backup selection and target alarms | Gateway diagnostics and VM backup after registration |

DNS stays with your external provider. This project creates no DNS zones or records. Use an existing domain, an issued ACM certificate and a matching IIS and Key Vault certificate. HTTPS only. No listener on port 80.

## Website inventory

| External host | IIS backend | Original template |
| --- | --- | --- |
| app1.DOMAIN | 8441 | [Neon Carbon](https://www.tooplate.com/view/2165-neon-carbon) |
| app2.DOMAIN | 8442 | [StackCraft](https://www.tooplate.com/view/2162-stackcraft) |
| app3.DOMAIN | 8443 | [Compass Travel](https://www.tooplate.com/view/2164-compass) |

The bootstrap downloads the originals from Tooplate on first boot and verifies SHA-256. Preserve the original notices and review the author's usage terms. ZIPs are excluded from version control. The templates serve static pages. Database content, credentials and application integration require a separate application release.

## Start here

1. Read [deployment and rollback](docs/deployment.md). Inventory existing resources before creating a new environment.
2. Configure a trusted Jenkins multibranch job and run CHECK on main. Review both validation passes.
3. Run PLAN and review the proposed AWS and Azure changes. The protected APPLY stage uses the exact saved plan.
4. Rehearse the migration and update the backend inputs only after both private VMs pass testing.

Use Terraform for the cloud infrastructure, Jenkins for orchestration and Azure Catalyst for the actual server rehost. No replacement Windows web VMs are precreated in Azure.

## Local review

```sh
python3 tests/check.py
terraform -chdir=infra init -backend=false -lockfile=readonly
terraform -chdir=infra fmt -check
terraform -chdir=infra validate
terraform -chdir=infra test
```

The Python test also accepts a local directory containing the three ZIPs. The infrastructure tests request plans using mock providers. A successful simulation still requires a real cloud plan and a disposable deployment rehearsal.
