# Power Platform and private Key Vault Terraform lab

This lab provides Azure infrastructure for testing Power Platform access to a private-only Key Vault. Follow the **[end-to-end lab guide](./PowerPlatformInstructions.md)** for prerequisites, commands, troubleshooting and cleanup.

## Setup order

1. Choose or create a managed Power Platform environment with Dataverse, and determine its Azure region and supported region pair.
2. Deploy the matching Azure infrastructure with Terraform.
3. Assign the required Key Vault roles and create a dummy secret from a privately connected client.
4. Create and link the Power Platform enterprise policy; test DNS and connectivity from both regions.
5. Create a secret environment variable and test retrieval from a cloud flow; review Key Vault audit logs.
6. Unlink the environment and remove the lab-owned policy before destroying the infrastructure; clean up other lab-owned resources.

The guide tests a **Dataverse secret environment variable**. The Azure Key Vault connector is a separate integration and can use a different connection identity.

## Architecture and boundaries

The default networks are `westus` (`10.60.0.0/16`) and `eastus` (`10.61.0.0/16`). Each has a `/24` private endpoint subnet and a `/24` delegated Power Platform subnet; the VNets are peered in both directions. Select nonoverlapping address spaces and the supported regional pair for your environment. This configuration requires two distinct regions and is not suitable unchanged for a single-region geography.

Terraform creates one Key Vault and **one private endpoint in the primary VNet**. Both VNets link to the private DNS zone and resolve the vault to that same endpoint; traffic from the secondary VNet crosses peering. This is not an independent regional endpoint. The vault uses Azure RBAC and disables public network access.

Each subnet has its own NSG with Azure's default rules, not restrictive outbound rules; NSG policies are enabled on both private endpoint subnets. Key Vault `AuditEvent` logs go to the `AzureDiagnostics` table in a Log Analytics workspace with 30-day retention. The workspace itself is not private-link enabled.

Terraform does **not** create the Power Platform environment, enterprise policy, role assignments, client, secret, environment variable or flow. The lab does not configure NAT or a firewall. Linking an environment can affect existing supported connectors and plug-ins; assess their connectivity first.

## Deployment safety

The vault name has a random suffix stored in Terraform state; a fresh deployment normally gets a new name, reducing collisions with soft-deleted vaults. The workspace name has an independent random suffix. Protect Terraform state and saved plans, which can contain sensitive data, and never commit them or credentials.

For an existing deployment, preserve the original state and region/address variables and review a fresh plan. **Moving from the former deterministic vault name to a random name replaces the vault and private endpoint.** Secrets and externally managed role assignments are not transferred; references to the old vault must be updated. The guide covers partial-deployment recovery and deliberate suffix regeneration.

Private endpoints, peering, Log Analytics and other resources can incur charges. Cleanup and soft-delete considerations are described in the [guide](./PowerPlatformInstructions.md#clean-up).
