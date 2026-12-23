# Power Platform to a private Azure Key Vault: lab guide

> Complete runbook for the Terraform lab in this folder. Begin by choosing the Power Platform environment and checking its region; then deploy Azure resources.

This lab proves that Power Platform can read an Azure Key Vault secret when the vault **accepts private connections only**.

Power Platform reaches the vault through **virtual network support (subnet delegation)** and a private endpoint. The vault has public network access disabled; the workspace and other services have their own network settings. This lab does not use a gateway.

When you finish, you will have:

- A Power Platform environment linked to an enterprise policy, with delegated subnets in **both** Azure regions of the environment's region pair.
- A Key Vault with public access disabled, reachable through one private endpoint and a private DNS zone.
- A secret environment variable and a cloud flow that reads it.
- Key Vault audit logs to help verify the request, its outcome and identity.

## Contents

1. [Architecture](#architecture)
2. [Key concepts](#key-concepts)
3. [Prerequisites](#prerequisites)
4. [Step 1: Choose the environment and find its region](#step-1-choose-the-environment-and-find-its-region)
5. [Step 2: Deploy the Azure infrastructure with Terraform](#step-2-deploy-the-azure-infrastructure-with-terraform)
6. [Step 3: Configure VNet support](#step-3-configure-vnet-support)
7. [Step 4: Test the network path from Power Platform](#step-4-test-the-network-path-from-power-platform)
8. [Step 5: Create the secret environment variable](#step-5-create-the-secret-environment-variable)
9. [Step 6: Read the secret from a cloud flow](#step-6-read-the-secret-from-a-cloud-flow)
10. [Step 7: Confirm in the Key Vault logs](#step-7-confirm-in-the-key-vault-logs)
11. [Troubleshooting](#troubleshooting)
12. [Clean up](#clean-up)
13. [Notes for production](#notes-for-production)
14. [References](#references)

---

## Architecture

```mermaid
flowchart LR
    subgraph PP["Power Platform environment (Managed Environment)"]
        FLOW["Cloud flow<br/>RetrieveEnvironmentVariableSecretValue"]
        EV["Environment variable<br/>type: Secret"]
        FLOW --> EV
    end

    subgraph AZ["Azure subscription (same Entra tenant)"]
        subgraph V1["VNet: primary region"]
            D1["Delegated subnet<br/>Microsoft.PowerPlatform/enterprisePolicies"]
            PE1["Private endpoint subnet<br/>Key Vault private endpoint"]
        end
        subgraph V2["VNet: secondary region"]
            D2["Delegated subnet<br/>Microsoft.PowerPlatform/enterprisePolicies"]
            PE2["Private endpoint subnet<br/>empty"]
        end
        DNS["Private DNS zone<br/>privatelink.vaultcore.azure.net<br/>linked to both VNets"]
        KV["Key Vault<br/>public access disabled<br/>Azure RBAC"]
        LAW["Log Analytics<br/>AuditEvent logs"]
    end

    EV -->|"Dataverse identity"| D1
    EV -.->|"failover"| D2
    D1 --> PE1 --> KV
    D2 -->|"peering"| PE1
    D1 -.-> DNS
    D2 -.-> DNS
    V1 <-->|"VNet peering"| V2
    KV --> LAW
```

Both delegated subnets resolve the vault to the **same primary-region endpoint**. The secondary path crosses VNet peering. This is not an independent regional Key Vault endpoint and will not provide that path if the primary endpoint or network is unavailable.

---

## Key concepts

| Term | What it means in this lab |
|---|---|
| **VNet support**, **subnet delegation**, "VNet injection" | Related parts of Power Platform private networking. Supported workloads use the delegated subnet for outbound calls. |
| **Enterprise policy** | An Azure resource (`Microsoft.PowerPlatform/enterprisePolicies`, kind `NetworkInjection`) that lists the delegated subnets. You link it to a Power Platform environment. |
| **Managed Environment** | A Power Platform environment setting. Must be turned on before you can link an enterprise policy. |
| **Secret environment variable** | A Dataverse component that points to a Key Vault secret. Dataverse reads the secret with its own identity (app ID `00000007-0000-0000-c000-000000000000`). It can be used from cloud flows, Copilot Studio and custom connectors, but **not directly from canvas or model-driven apps**. |
| **Azure Key Vault connector** | A separate premium connector that can also use VNet support. Its connection identity is not necessarily the Dataverse identity used by secret environment variables. |
| Virtual network data gateway | **Not used.** It serves Power BI and Power Platform dataflows only. |
| On-premises data gateway | **Not used.** |

---

## Prerequisites

### Roles and access

| Need | Why | Where |
|---|---|---|
| **Power Platform Administrator** Entra role | Link the policy and run the diagnostic cmdlets. | Microsoft Entra admin center → Roles and admins |
| PIM activation, if your admin roles are *eligible* | Eligible roles do nothing until activated | Entra admin center → ID Governance → Privileged Identity Management → My roles → Activate |
| **System Administrator** security role in the environment | Create solutions, environment variables and flows. Admin roles don't grant it automatically. | Power Platform admin center → Manage → Environments → *your environment* → **Membership** → **Add me** |
| Azure permissions to deploy the lab and enterprise policy; role-assignment permissions when granting access | Terraform and manual policy / role setup | Azure subscription or appropriate resource scope |
| **Key Vault Secrets Officer** on the vault | Create the test secret | Key Vault → Access control (IAM) |
| **Key Vault Secrets User** on the vault, for the person who creates the environment variable | Saving the variable checks this user's access | Key Vault → Access control (IAM) |

> If a role is PIM-eligible, activate it before use. Check [Power Platform's PIM guidance](https://learn.microsoft.com/power-platform/admin/manage-high-privileged-admin-roles) for self-elevation and expiry behavior.

### Licenses

- A **premium** Power Automate license or trial for the account that runs the test flow. The Dataverse **Perform an unbound action** step and the Key Vault connector are both premium.
- Check the current licensing for your environment and test. A flow is required for the end-to-end retrieval in Step 6; saving a reference alone is not proof that the flow can retrieve it.

### Capacity

- Creating a Production or Sandbox environment needs **at least 1 GB of available Dataverse database capacity** in the tenant.

### Tools

- Terraform 1.9 or later
- Azure CLI
- PowerShell 7 (or Windows PowerShell 5.1) with the Az modules
- The Power Platform enterprise policies module:

```powershell
Install-Module -Name Microsoft.PowerPlatform.EnterprisePolicies
Import-Module Microsoft.PowerPlatform.EnterprisePolicies
```

### Azure subscription

- Must be in the **same Microsoft Entra tenant** as the Power Platform environment. Cross-tenant Key Vault access isn't supported.
- Ensure the required resource providers (`Microsoft.Network`, `Microsoft.PowerPlatform`, `Microsoft.KeyVault`, `Microsoft.OperationalInsights` and `Microsoft.Insights`) are registered. If needed, an authorized administrator can register them after selecting the subscription in Step 2.

---

## Step 1: Choose the environment and find its region

> **Do this before you deploy anything in Azure.** The Azure regions you deploy to depend on where Power Platform placed the environment, and you may not get to choose.

### 1.1 Understand region placement

- When you create an environment, many tenants now see a **Macro Region Geography** list (for example *North America*) instead of individual regions. Power Platform then picks the datacenter region inside that boundary.
- Initial placement can influence later environments, but capacity and other conditions can change placement; verify each environment.
- To choose a specific region (for example Canada), the tenant needs **Advanced Data Residency** on 100% of its paid Microsoft 365 seats.
- Existing environments keep their current region.

> **Lab result:** choosing *North America* placed the environment in the **United States (westus)**. Canada couldn't be selected, so the Azure side of the lab was built in `westus` and `eastus`.

### 1.2 Create or pick the environment

VNet support works with these environment types:

| Type | Supported |
|---|---|
| Production | Yes |
| Default | Yes |
| Sandbox | Yes (recommended for this lab) |
| Developer | Yes |
| Trial | No |
| Dataverse for Teams | No |

To create one, go to the Power Platform admin center → **Manage** → **Environments** → **New**. Choose a supported type and add a Dataverse data store.

### 1.3 Turn on Managed Environment

Go to the Power Platform admin center → **Manage** → **Environments**, select the environment, then select **Enable Managed Environments** in the command bar.

### 1.4 Get the environment ID

Go to the Power Platform admin center → **Manage** → **Environments**, select the environment, and copy **Environment ID** from the **Details** card.

The Default environment's ID looks like `Default-<tenant-id>`. Other environments use a plain GUID.

### 1.5 Find the environment's Azure region

```powershell
$TenantId      = "<tenant-id>"
$EnvironmentId = "<environment-id>"

Connect-AzAccount -Tenant $TenantId -Scope Process
Get-EnvironmentRegion -EnvironmentId $EnvironmentId -TenantId $TenantId -ForceAuth
```

If authentication uses the wrong account or tenant, use the module's `-ForceAuth` option and check the active account. Avoid clearing all saved Azure contexts on a shared machine.

### 1.6 Map the region to its Azure region pair

For a geography with a regional pair, create delegated VNets in **both** Azure regions for the environment's Power Platform region. This applies to production and non-production environments alike.

If the region has more than one possible pair, use the pair that contains the region `Get-EnvironmentRegion` returned. For example, `westus` means **`westus` and `eastus`**.

| Power Platform region | Azure regions |
|---|---|
| United States | eastus, westus |
| Canada | canadacentral, canadaeast |
| Europe | westeurope, northeurope |
| UK | uksouth, ukwest |
| France | francecentral, francesouth |
| Germany | germanynorth, germanywestcentral |
| Switzerland | switzerlandnorth, switzerlandwest |
| Norway | norwaywest, norwayeast |
| Sweden | swedencentral |
| Italy | italynorth |
| Australia | australiasoutheast, australiaeast |
| Japan | japaneast, japanwest |
| India | centralindia, southindia |
| Asia | eastasia, southeastasia |
| Singapore | southeastasia |
| Korea | koreasouth, koreacentral |
| Brazil | brazilsouth, brazilsoutheast |
| South Africa | southafricanorth, southafricawest |
| UAE | uaenorth, uaecentral |

This table is a snapshot. Check the current list in the [VNet support overview](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview) before you deploy.

Record the two values for Step 2:

- **Primary region:** the value returned by `Get-EnvironmentRegion` (lab: `westus`).
- **Secondary region:** the other region in the pair (lab: `eastus`).

This Terraform configuration always creates two VNets in different regions; it is intended for a supported two-region geography, not a single-region geography.

---

## Step 2: Deploy the Azure infrastructure with Terraform

Configuration: [main.tf](./main.tf) · [variables.tf](./variables.tf) · [outputs.tf](./outputs.tf)

### 2.1 What the scripts deploy

| Resource | Region | Notes |
|---|---|---|
| Resource group, Key Vault and workspace | Primary | Vault uses Azure RBAC and disables public access. |
| Two VNets and delegated Power Platform subnets | Primary and secondary | `/24` delegated subnet in each VNet. |
| Private endpoint subnets | Primary and secondary | `/24` in each VNet; only the primary contains a Key Vault endpoint. |
| VNet peering | Both directions | The secondary VNet reaches the primary private endpoint across peering. |
| Private DNS zone `privatelink.vaultcore.azure.net` | Global | Linked to both VNets; the endpoint manages its DNS record. |
| NSGs | Both regions | One per subnet, with Azure default rules; NSG policies apply to private endpoints. |
| Log Analytics workspace + diagnostic setting | Primary | `AuditEvent` to `AzureDiagnostics`, 30-day workspace retention. |

Terraform does **not** create an enterprise policy, Power Platform environment, role assignments, test client, secret, connector, flow, or NAT gateway. Complete those manual steps below. The workspace itself is not private-link enabled.

### 2.2 Size the subnets

- This configuration derives a `/24` for each subnet from each VNet's `/16`; it does not accept a `/27` subnet override.
- **Guidance:** plan 25–30 IP addresses per production environment and 6–10 per non-production environment, plus the 5 addresses Azure reserves in every subnet.
- Both delegated subnets must have the **same number of available IP addresses**.
- You can't change a delegated subnet's address range while an environment uses it.

### 2.3 Set the region variables

The actual variables are `location`, `secondary_location`, `resource_group_name`, `vnet_address_prefix` and `secondary_vnet_address_prefix`. Defaults are `westus`, `eastus`, `10.60.0.0/16` and `10.61.0.0/16`. Select nonoverlapping networks and the supported pair identified in Step 1. For an existing deployment, preserve its original region and address variables; changing them can replace resources.

### 2.4 Deploy

From this directory in PowerShell, substitute your subscription and the regions identified in Step 1:

```powershell
$SubscriptionId = "<subscription-id>"
$PrimaryRegion = "westus"
$SecondaryRegion = "eastus"
az login --tenant $TenantId
az account set --subscription $SubscriptionId
Set-AzContext -SubscriptionId $SubscriptionId -Tenant $TenantId -Scope Process
$env:ARM_SUBSCRIPTION_ID = $SubscriptionId
$env:TF_VAR_location = $PrimaryRegion
$env:TF_VAR_secondary_location = $SecondaryRegion
terraform init
terraform validate
terraform test
terraform plan -out lab.tfplan
```

Review the plan for unexpected changes before applying it:

```powershell
terraform apply lab.tfplan
terraform output
```

`terraform test` mocks Azure and creates no Azure resources. Use the same variables for subsequent commands. Outputs include `resource_group_name`, `virtual_network_id`, `secondary_virtual_network_id`, `powerplatform_subnet_name`, `secondary_powerplatform_subnet_name`, `key_vault_name`, `key_vault_id`, `private_endpoint_ip` and `log_analytics_workspace_name`.

State and saved plans can contain sensitive data: protect them and never commit them. The vault has a random suffix retained in state across normal applies. A fresh deployment after `terraform destroy` gets a new suffix, although a name collision is still possible.

If you start a new shell for later steps, sign in again, restore `$TenantId`, `$EnvironmentId`, `$SubscriptionId`, `$PrimaryRegion` and `$SecondaryRegion`, select the same Azure subscription, and restore the Terraform variable values used for deployment. Run Terraform commands from this lab directory.

### 2.5 Watch out for

- **Vault replacement.** If a change forces Terraform to replace the Key Vault (for example a new location), the new vault starts empty. If its name changes too, every environment variable that points to the old vault breaks. Look for `must be replaced` on the vault in the plan output.
- **Existing deterministic vault name.** Updating an older lab deployment to the random name replaces the vault and private endpoint. Secrets and external role assignments are not transferred. Plan for downtime, migration and connector changes.
- **DNS servers.** Set the VNets' DNS servers before you link the policy. Changing them later means unlinking, waiting 30 minutes, and linking again (see Step 3.4).
- **Writing secrets to a private vault.** Once public access is disabled, Terraform and the Azure portal can't read or write secrets from a machine outside the VNet. The portal's Secrets page shows an access error. This is expected.
- **Partial apply.** Verify the VNets and vault exist and have provisioning state `Succeeded`, and check for resources Azure retained outside Terraform state. Keep the state; review a fresh plan instead of destroying the lab or reusing an old plan. Import retained resources if necessary. Check Azure activity logs if errors persist.
- **Unavailable generated vault name.** A suffix stored in existing state does not automatically change if the vault was deleted outside Terraform or the name is unavailable. To deliberately generate another, review `terraform plan -replace="random_id.key_vault_name" -out lab.tfplan` before applying. If the vault still exists, this replaces it and its private endpoint, with the data, access and downtime implications above.

### 2.6 Create the test secret

First grant access manually at the vault's **Access control (IAM)** page. Terraform does not assign these roles:

- Give the seeding identity **Key Vault Secrets Officer** or equivalent permission to create the dummy secret.
- Give each user who creates or uses the secret environment variable **Key Vault Secrets User**, and also give that role to the tenant's Dataverse service principal with application ID `00000007-0000-0000-c000-000000000000`. See Microsoft's [identity and role instructions](https://learn.microsoft.com/power-apps/maker/data-platform/environmentvariables-azure-key-vault-secrets#configure-azure-key-vault). Role propagation can take time.

Use an existing client with private network connectivity and DNS to the endpoint, or provision one separately in a non-delegated subnet. This lab does not create a client. Link the private zone and configure routing / DNS forwarding for the client's VNet as needed. Run this there after signing into Azure CLI:

```powershell
$Vault = "<key-vault-name>" # terraform output -raw key_vault_name from the Terraform directory
Resolve-DnsName "$Vault.vault.azure.net"
Test-NetConnection "$Vault.vault.azure.net" -Port 443
az keyvault secret set --vault-name $Vault --name pp-test-secret --value "non-sensitive-lab-value" --output none
```

DNS should return `terraform output -raw private_endpoint_ip` and TCP 443 should succeed. Do not put real secrets in Terraform variables, state, saved plans, command history or the repository. This procedure leaves public access disabled.

---

## Step 3: Configure VNet support

### 3.1 Create the enterprise policy

Terraform does not create the policy. If a policy already exists, inspect it and follow Microsoft's guidance rather than blindly creating another.

`-PolicyLocation` is the Power Platform geography, not an Azure region. The lab used `unitedstates`. To list the supported values:

```powershell
((Get-AzResourceProvider -ProviderNamespace Microsoft.PowerPlatform).ResourceTypes |
    Where-Object ResourceTypeName -eq enterprisePolicies).Locations
```

```powershell
$ResourceGroup = terraform output -raw resource_group_name
$PolicyName = "pp-vnet-policy"
$PolicyLocation = "unitedstates" # change to your Power Platform geography
$Vnet1Id = terraform output -raw virtual_network_id
$Vnet2Id = terraform output -raw secondary_virtual_network_id
$Subnet1 = terraform output -raw powerplatform_subnet_name
$Subnet2 = terraform output -raw secondary_powerplatform_subnet_name

New-SubnetInjectionEnterprisePolicy `
    -SubscriptionId $SubscriptionId `
    -ResourceGroupName $ResourceGroup `
    -PolicyName $PolicyName `
    -PolicyLocation $PolicyLocation `
    -VirtualNetworkId $Vnet1Id -SubnetName $Subnet1 `
    -VirtualNetworkId2 $Vnet2Id -SubnetName2 $Subnet2 `
    -TenantId $TenantId
```

If someone else will link the policy to the environment, give that person the **Reader** role on the enterprise policy resource.

### 3.2 Link the policy to the environment

Set the policy ARM ID even if you will link it through the admin center. If using an existing policy, use its actual resource ID instead.

```powershell
$PolicyArmId = "/subscriptions/$SubscriptionId/resourceGroups/$ResourceGroup/providers/Microsoft.PowerPlatform/enterprisePolicies/$PolicyName"
```

**Option A: PowerShell**

```powershell
Enable-SubnetInjection -EnvironmentId $EnvironmentId -PolicyArmId $PolicyArmId -TenantId $TenantId
```

Add `-ForceAuth` if you need to sign in with a different account.

**Option B: Power Platform admin center**

Go to **Security** → **Data and privacy** → **Azure Virtual Network policies**. Select the environment, select the policy, and select **Save**.

### 3.3 Confirm the link

1. Go to the Power Platform admin center → **Manage** → **Environments** and select the environment.
2. Select **History** in the command bar.
3. Wait until the status shows **Succeeded**.

Linking or unlinking can cause up to **30 minutes** of instability while connections move to the delegated subnet. Wait before testing.

### 3.4 Changing the configuration later

| Change | How |
|---|---|
| Unlink the environment | `Disable-SubnetInjection -EnvironmentId $EnvironmentId` |
| Change the VNet's DNS servers | Unlink every environment from the policy, change DNS, wait 30 minutes, then link again |
| Change a delegated subnet's address range | Not possible while in use. Unlink first. |

---

## Step 4: Test the network path from Power Platform

These cmdlets run their tests **from your delegated subnet**, using the DNS settings of its VNet. Test both regions.

```powershell
$VaultHost = "$(terraform output -raw key_vault_name).vault.azure.net"
$Regions = $PrimaryRegion, $SecondaryRegion
terraform output -raw private_endpoint_ip

foreach ($Region in $Regions) {
    Test-DnsResolution       -EnvironmentId $EnvironmentId -TenantId $TenantId -HostName    $VaultHost -Region $Region
    Test-NetworkConnectivity -EnvironmentId $EnvironmentId -TenantId $TenantId -Destination $VaultHost -Port 443 -Region $Region
    Test-TLSHandshake        -EnvironmentId $EnvironmentId -TenantId $TenantId -Destination $VaultHost -Port 443 -Region $Region
}
```

| Result | Meaning | Fix |
|---|---|---|
| The primary endpoint IP from `terraform output -raw private_endpoint_ip` in both regions | DNS is consistent with the lab's single endpoint | — |
| Public IP in one region | The DNS zone isn't linked to that region's VNet, or custom DNS servers don't resolve `privatelink.vaultcore.azure.net` | Link the zone to both VNets, or forward the zone from your DNS servers |
| Private IP, but the connection fails | NSG, routing, firewall, peering, or the private endpoint isn't approved | Allow outbound 443, check peering in both directions, check the endpoint shows **Approved** |
| The cmdlet says the environment isn't linked, or fails with Forbidden | The link isn't finished, or your account lacks the Power Platform Administrator role | Check Step 3.3. Run `Test-AccountPermissions`. |

---

## Step 5: Create the secret environment variable

1. Make sure you're System Administrator in the environment (**Membership** → **Add me**; see [Prerequisites](#roles-and-access)).
2. Go to [make.powerapps.com](https://make.powerapps.com) and use the environment picker (top right) to select the linked environment.
3. Select **Solutions** → **New solution**. Enter a display name, pick a publisher, and select **Create**.
4. Open the solution and select **Objects** in the left menu. **New** isn't available on the Overview page.
5. Select **New** → **More** → **Environment variable**.
6. Fill in:
   - **Display name:** for example *KV test secret*
   - **Data type:** Secret
   - **Secret store:** Azure Key Vault
   - **New Azure Key Vault value reference:** Azure Subscription ID, Resource Group Name, Azure Key Vault Name, Secret Name (`pp-test-secret`)
7. Select **Save**.
8. Note the variable's **Name**, which includes the publisher prefix (for example `cr123_kvtestsecret`). The flow needs the Name, not the display name.

Saving validates user access in the background. Do not treat a successful save alone as proof that the flow successfully retrieved the secret; run Step 6 and examine the audit records.

If the save fails, see [Troubleshooting](#troubleshooting). The portal can show a generic message for permission, network and missing-secret problems; correlate diagnostics with any available Key Vault logs.

---

## Step 6: Read the secret from a cloud flow

Requires a premium license or trial ([Prerequisites](#licenses)).

1. In the solution, go to **Objects** → **New** → **Automation** → **Cloud flow** → **Instant**.
2. Enter a name, select **Manually trigger a flow**, and select **Create**.
3. Add a step: **Microsoft Dataverse** → **Perform an unbound action**.
   - **Action name:** `RetrieveEnvironmentVariableSecretValue`
   - **EnvironmentVariableName:** the variable's **Name** from Step 5
4. Rename the action to `GetSecret` (**…** → **Rename**).
5. On `GetSecret`, go to **…** → **Settings** and turn on **Secure outputs**, so the secret doesn't show in the run history.
6. Select **Save**, then **Test** → **Manually** → **Run flow**.

**Expected result:** a green check on `GetSecret`. Correlate the run with the audit records in Step 7; do not print the value into run history.

> **Don't return secret values to apps.** Anything a flow returns to a canvas app reaches the user's browser. In real solutions, the flow should use the secret itself (for example in an HTTP action with **Secure inputs**) and return only the result.

---

## Step 7: Confirm in the Key Vault logs

Open **Key vault** → **Monitoring** → **Logs**, or the Log Analytics workspace → **Logs**. Allow a few minutes for new events to arrive.

The lab's diagnostic setting writes `AuditEvent` to **AzureDiagnostics**. Replace the placeholder with `terraform output -raw key_vault_id`:

```kusto
AzureDiagnostics
| where TimeGenerated > ago(24h)
| where ResourceProvider =~ "MICROSOFT.KEYVAULT" and Category == "AuditEvent"
| where _ResourceId =~ "<key-vault-resource-id>"
| extend CallerIP = tostring(column_ifexists("CallerIPAddress", "")),
         AppId = tostring(column_ifexists("identity_claim_appid_g", "")),
         HttpStatus = tostring(column_ifexists("httpStatusCode_d", "")),
         PrivateEndpoint = tostring(column_ifexists("privateEndpointId_s", "")),
         RequestUri = tostring(column_ifexists("requestUri_s", ""))
| project TimeGenerated, OperationName, ResultType, ResultSignature,
          HttpStatus, CallerIP, AppId, PrivateEndpoint, RequestUri
| order by TimeGenerated desc
| take 100
```

Correlate the run time, `SecretGet` operation, result, request URI and caller identity. The Dataverse application ID is `00000007-0000-0000-c000-000000000000`; a Key Vault connector can use a different identity. Optional fields vary by event and may be empty. Confirm private DNS and TCP connectivity from **both** regions in Step 4, the endpoint connection is approved, and vault public access is disabled. A successful flow plus these checks and matching audit evidence supports the private-path test; do not infer the path solely from an absent or populated optional field.

A `403` can reflect authorization **or network restrictions**; `404` can indicate the wrong vault or missing secret. If no record appears, allow for ingestion delay and check the diagnostic setting, query time range, workspace and correct vault before assuming the request never arrived. Logs are retained for 30 days by default and may contain sensitive metadata. Access and ingestion can incur charges. Check existing settings, including Azure Policy-managed ones, to avoid duplicate ingestion or exceeding Azure's setting limit.

---

## Troubleshooting

| Symptom | Likely cause | Fix |
|---|---|---|
| Environment creation: *"your org (tenant) needs at least 1 GB of database capacity"* | Not enough Dataverse capacity in the tenant | Free up capacity, use pay-as-you-go billing, or use an existing environment |
| Capacity page: *"You don't have access to view this page"* | Admin role not active | Activate the role in PIM, then sign out and back in |
| Only a *Macro Region Geography* list when creating an environment | The tenant doesn't have Advanced Data Residency | Expected. Run `Get-EnvironmentRegion` and build Azure in that region pair. |
| Cmdlet signs in to the wrong tenant, or reports `no_tokens_found` | The module reused a different sign-in or authentication failed | Sign in with `Connect-AzAccount -Tenant <tenant-id> -Scope Process`, pass `-TenantId` and use `-ForceAuth`; do not clear saved contexts for all users. |
| `Test-AccountPermissions` returns False, or *"User does not have the required role"* | Required role not present or activated | Check the account, role assignment and PIM activation, then reauthenticate. |
| Variable save: *"Access to Key Vault is blocked by network configuration"* | The request didn't arrive privately: policy not linked, VNets in the wrong regions, DNS zone not linked, or no route to the endpoint | Check Steps 1.5, 3.3 and 4. **Don't** turn public access back on; Power Platform isn't covered by "trusted Microsoft services". |
| Variable save or flow: *"User is not authorized to read secrets …"* | Generic message for several causes | Check network diagnostics and Key Vault logs (Step 7); a 403 can be network or permissions, and a missing log can also be ingestion delay. |
| 403 in the Key Vault log | Network restrictions, missing Key Vault Secrets User for the Dataverse service principal or user, or incorrect permission model | Check network-path diagnostics and authorization details; assign the appropriate roles using **Azure RBAC**. Key Vault Reader alone isn't enough. |
| 404 in the Key Vault log | Secret not in this vault | Check the vault and secret names, deleted secrets (`az keyvault secret list-deleted` from a private client), and whether Terraform replaced the vault. |
| `Test-DnsResolution` returns a public IP | Private DNS zone not linked to that VNet, or custom DNS doesn't forward the zone | Link `privatelink.vaultcore.azure.net` to both VNets |
| Solution page: *"One or more commands are unavailable due to your current privileges"* | No System Administrator role in the environment, or it expired with PIM | **Membership** → **Add me**, then reload the page. *Deploy* and *Apply Upgrade* stay greyed out for unrelated reasons. |
| No **New** button in the solution | You're on the Overview page | Select **Objects** |
| Flow designer asks for a license | The Dataverse action is premium | Start a trial or use an appropriately licensed account. Saving a variable alone does not prove flow retrieval. |
| Flow: environment variable not found | The display name was used | Use the **Name** with the publisher prefix |
| Portal Secrets page or `az keyvault secret` fails from your machine | The vault is private | Expected outside the private network. Use a connected client as in Step 2.6. |
| `InUseSubnetCannotBeDeleted` or `SubnetMissingRequiredDelegation` when deleting a VNet or subnet | The enterprise policy still uses the subnet | Unlink and remove the policy first (see Clean up) |

---

## Clean up

Order matters. Azure won't delete a delegated subnet while an enterprise policy uses it.

1. **Unlink** the environment:

   ```powershell
   Disable-SubnetInjection -EnvironmentId $EnvironmentId
   ```

2. **Remove the lab-created enterprise policy** after unlinking has completed and checking that no other environment uses it. Do not remove a shared or pre-existing policy. Restore `$PolicyArmId` and `$TenantId` if you opened a new shell:

   ```powershell
   Remove-SubnetInjectionEnterprisePolicy -PolicyResourceId $PolicyArmId -TenantId $TenantId
   ```
3. **Destroy the infrastructure:** First remove any lab-owned external client or DNS links that depend on the lab network. If a shared policy or other resources still depend on the lab, do not destroy it until those dependencies are resolved. Review the destroy plan; Terraform also manages the resource group, so check for resources outside its state before deleting it.

   ```powershell
   terraform destroy
   ```

4. **Key Vault soft delete:** the name remains reserved during the retention period. The next fresh deployment generates a different name. Do not purge a vault unless an authorized administrator deliberately chooses to permanently delete its contents.
5. **Other lab-owned resources:** delete the test solution, environment variable and flow, and no-longer-needed role assignments. If created only for the lab, also remove any pay-as-you-go billing plan and the test environment.

---

## Notes for production

- **Check the region first.** Run `Get-EnvironmentRegion` for every environment involved. Macro-region placement can differ from your Azure network.
- **Cover both regions.** Both delegated subnets require DNS and a route to the vault. This lab uses one primary endpoint over peering; design independent regional connectivity separately if required.
- **Budget for licensing.** Check Managed Environment, Dataverse action, connector and flow licensing for your scenario.
- **Use a dedicated environment.** Every licensed user in the tenant has access to the Default environment.
- **Keep secrets server-side.** Use secret environment variables from flows, keep **Secure inputs** and **Secure outputs** on, and never return secret values to apps.
- **Check whose identity reads the secret.** For flows called from apps, check the **Run only users** settings. With the flow creator's connection, every app user reaches the secret through the creator's permissions.
- **Use one vault per environment**, so a breach in one environment doesn't expose the others.
- **Copilot Studio** needs extra setup: Key Vault Secrets User for the *Microsoft Copilot Studio Service*, plus an `AllowedBots` or `AllowedEnvironments` tag on the secret.
- **Review outbound calls before linking.** Once linked, all supported connector and plug-in calls run in your subnet under your network rules. Check existing flows and plug-ins that call public endpoints, and add a NAT gateway if you need controlled internet access.
- **Schedule a change window.** Linking or unlinking can cause up to 30 minutes of instability.
- **Early release cycle environments** can't share an enterprise policy with other environments.
- **Other targets need publicly trusted certificates.** Power Platform only accepts endpoints with publicly trusted TLS certificates. This doesn't affect Key Vault, but it matters for on-premises targets.

---

## References

- [Microsoft Azure Virtual Network support for Power Platform (overview)](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-overview)
- [Set up virtual network support for Power Platform](https://learn.microsoft.com/en-us/power-platform/admin/vnet-support-setup-configure)
- [Troubleshoot virtual network issues](https://learn.microsoft.com/en-us/troubleshoot/power-platform/administration/virtual-network)
- [Use environment variables for Azure Key Vault secrets](https://learn.microsoft.com/en-us/power-apps/maker/data-platform/environmentvariables-azure-key-vault-secrets)
- [Resolve environment variable Key Vault auth errors](https://learn.microsoft.com/en-us/troubleshoot/power-platform/dataverse/working-with-solutions/environment-variable-key-vault-auth-error)
- [Power Platform and Dynamics 365 macro region geography](https://learn.microsoft.com/en-us/power-platform/admin/macro-regions)
- [Manage admin roles with Microsoft Entra PIM (self-elevation)](https://learn.microsoft.com/en-us/power-platform/admin/manage-high-privileged-admin-roles)
- [Create and manage environments](https://learn.microsoft.com/en-us/power-platform/admin/create-environment)
- [Microsoft.PowerPlatform.EnterprisePolicies module](https://learn.microsoft.com/en-us/powershell/module/microsoft.powerplatform.enterprisepolicies/?view=pa-ps-latest)
- [PowerPlatform-EnterprisePolicies on GitHub](https://github.com/microsoft/PowerPlatform-EnterprisePolicies)
- [Azure Key Vault connector reference](https://learn.microsoft.com/en-us/connectors/keyvault/)
- [Pay-as-you-go meters](https://learn.microsoft.com/en-us/power-platform/admin/pay-as-you-go-meters)
