# AWS → Azure | Windows application migration

A production-style migration lab. Two private Windows IIS hosts serve three static demo websites behind an AWS Application Load Balancer. Azure Application Gateway WAF v2 accepts the two private IPs after the servers are rehosted.

**No custom domain required.** Use the AWS-generated load balancer address during source testing and the Azure gateway's static public IP after migration. Terraform creates no Route 53 hosted zones, Azure DNS zones, public VM IPs or public database endpoints.

> **Lab security:** Both the frontend and IIS backend use HTTP for this domain-free demonstration. WAF and private networking do not provide transport encryption. Do not use real credentials, customer data, or production transactions over these web endpoints. Demo contact fields are disabled. Before serving sensitive or production traffic, implement a trusted HTTPS endpoint and end-to-end TLS.

## Architecture

| Layer | AWS source | Azure destination |
| --- | --- | --- |
| Network | VPC 10.10.0.0/16, two zonal NAT gateways | VNet 10.20.0.0/16, NAT, Bastion, isolated test VNet |
| Ingress | HTTP ALB (80), managed AWS WAF rules | HTTP Application Gateway WAF v2 (80), prevention |
| Compute | Two private Windows EC2s, Fleet Manager | Private VMs created through migration, then registered as backends |
| Data | Private Multi-AZ RDS SQL Server Standard | Private SQL Managed Instance, General Purpose |
| Operations | Backup selection, target alarms | Gateway diagnostic logs, VM backups after registration |

Cloud-provided DNS resolution must remain available for AWS service endpoints, the generated ALB address and the database endpoint. No independently managed DNS service, certificate, ACM ARN or Key Vault certificate input is required.

## Applications

Both gateways use URL path rules, so the original path reaches IIS unchanged. Each application has a dedicated IIS site, application pool, backend port and health file. Static assets are stored under their matching path prefix.

| Application | Path | IIS HTTP port | Template |
| --- | --- | ---: | --- |
| Neon Carbon | /app1/ | 8081 | [Tooplate 2165](https://www.tooplate.com/view/2165-neon-carbon) |
| StackCraft | /app2/ | 8082 | [Tooplate 2162](https://www.tooplate.com/view/2162-stackcraft) |
| Compass Travel | /app3/ | 8083 | [Tooplate 2164](https://www.tooplate.com/view/2164-compass) |

The root URL displays links to all three sites. Use trailing slashes on the application URLs for consistent relative asset resolution. The bootstrap downloads the originals from Tooplate and verifies the pinned SHA-256 hashes. Preserve license notices and review the original usage terms. The templates remain static; integration with the SQL database is a separate application release.

## Repository

- `infra/` — Terraform configuration, pinned provider versions and mock tests.
- `apps/` — Windows bootstrap and template checksums.
- `tests/` — Static configuration and asset checks, endpoint test harness, live HTTP checks.
- `docs/deployment.md` — Prerequisites, migration, cutover and rollback.

## Run with Jenkins

1. Read the [deployment guide](docs/deployment.md). Configure a trusted multibranch job and the required credentials.
2. Run **CHECK** to download assets, check the route contract, run test harnesses, validate provider schemas and run Terraform mock plans twice.
3. Run **PLAN** to review proposed resources, cost and any replacements.
4. Run **APPLY** only on the reviewed main branch. Jenkins requires approval, applies the saved plan, and checks the corresponding live endpoint twice. The Azure test is deferred until both target VMs are registered.
5. Rehearse server and SQL migration, validate backend health and compare the data. Switch the published application links from AWS to Azure.

## Local validation

```sh
terraform -chdir=infra init -backend=false -lockfile=readonly
terraform -chdir=infra fmt -check
python3 tests/check.py
python3 -m unittest discover -s tests -p 'test_*.py'
terraform -chdir=infra validate
terraform -chdir=infra test
```

Use a local directory of verified ZIPs as the optional argument to `tests/check.py`, or set `TOOPLATE_CACHE_DIR` on the trusted Jenkins agent. Fresh downloads in this workspace returned HTTP 403, so the archived originals were used for repeat checks; Windows instances must still have access to the upstream downloads. For live acceptance:

```sh
python3 tests/smoke.py "http://$(terraform -chdir=infra output -raw alb)"
# After both migrated VMs are registered and healthy:
python3 tests/smoke.py "http://$(terraform -chdir=infra output -raw gateway)"
terraform -chdir=infra output aws_app_urls
terraform -chdir=infra output azure_app_urls
```

**Validation status:** Pinned provider initialization succeeded, formatting and static checks were run twice, and the local HTTP harness checked correct routes and rejected wrong content/missing assets. This build environment still blocks the Unix sockets required by the provider plugins. Provider validation and mock plans must pass in Jenkins before applying. A real cloud plan, Windows bootstrap, live routing, database migration and failover remain unverified.
