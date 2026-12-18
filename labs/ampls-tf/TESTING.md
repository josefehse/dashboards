# Testing workspace access from the Windows VM

This runbook tests the lab in stages, separating authentication, DNS, network access, and queries. Run data-plane tests **inside the spoke Windows VM**, connected through Developer Bastion, not from Cloud Shell or your workstation.

The current Terraform creates the baseline only. Tools, test identities, stage switches, and synthetic ingestion are **not** preconfigured. The Terraform edits below are manual, incremental lab exercises.

## Workspaces and expected results

- **LAW1**: `law-ampls-<suffix>`, already associated with AMPLS.
- **LAW2**: `law-unlinked-<suffix>`, initially not associated with AMPLS.

AMPLS association alone does not make a workspace private-only. Both workspaces initially allow public ingestion and queries.

| Stage | Change | LAW1 query | LAW2 query |
| --- | --- | --- | --- |
| A | Baseline: Azure-provided spoke DNS, both workspaces public-enabled | Pass | Pass |
| B | Disable LAW1 public queries and ingestion; leave DNS unchanged | Fail | Pass |
| C | Configure spoke DNS to use the hub resolver | Pass | Pass |
| D | Disable LAW2 public queries and ingestion, but leave it outside AMPLS | Pass | Fail |
| E | Associate LAW2 with the existing AMPLS | Pass | Pass |

Keep AMPLS `query_access_mode` and `ingestion_access_mode` set to `"Open"` through these stages. In particular, Open query mode allows access to a public-enabled workspace outside AMPLS.

## 1. Prepare the VM and identity

### Tools

PowerShell 7 is recommended. Windows PowerShell 5.1 can also run the basic tests with compatible Az modules. No Azure CLI, Azure Monitor Agent, or GUI query tool is required.

In PowerShell on the VM, install the two modules:

```powershell
Install-Module Az.Accounts -Repository PSGallery -Scope CurrentUser
Install-Module Az.OperationalInsights -Repository PSGallery -Scope CurrentUser
Import-Module Az.Accounts
Import-Module Az.OperationalInsights
```

Installation requires outbound HTTPS to PowerShell Gallery and its download dependencies. Azure authentication and queries also require their respective endpoints to be reachable. If downloads or authentication fail, resolve that separately before interpreting a workspace query failure.

These tools could later be preinstalled with a VM Custom Script Extension or an image build. That automation is not part of the current deployment.

### Authentication

For the current lab, use an interactive Entra identity with **Log Analytics Reader** on both workspaces. Have an administrator grant the role if needed, allow time for propagation, and keep the same identity throughout the stages.

```powershell
$SubscriptionId = "<subscription-id>"
Connect-AzAccount -Subscription $SubscriptionId
```

If browser authentication is unavailable in the VM session, use `Connect-AzAccount -UseDeviceAuthentication -Subscription $SubscriptionId` where permitted by your organization's policies.

An automation alternative is a system-assigned VM managed identity with Log Analytics Reader scoped to each workspace, using `Connect-AzAccount -Identity -Subscription $SubscriptionId`. The current VM does **not** have that identity or those role assignments; add them before using this alternative. Do not embed credentials in scripts or Terraform.

### Workspace identifiers

Obtain each workspace's **Workspace ID GUID** from its Azure portal Overview page. The current Terraform outputs `workspace_id` and `unlinked_workspace_id` are **ARM resource IDs**, not the GUIDs accepted by the query command.

Alternatively, after signing in and selecting the subscription, list workspace names and IDs with PowerShell:

```powershell
Get-AzOperationalInsightsWorkspace | ft Name, CustomerId
```

Use the `CustomerId` GUID for each workspace in the mapping below. The command lists workspaces your identity can read in the selected subscription.

```powershell
$WorkspaceIds = [ordered]@{
    LAW1 = "<linked-workspace-guid>"
    LAW2 = "<unlinked-workspace-guid>"
}
$ResolverIp = "10.50.3.4"
```

If the hub prefix was customized, use the value from `terraform output -raw resolver_inbound_ip`, run in the Terraform working directory, instead.

## 2. Repeatable query and network checks

### Query both workspaces

Run this block after each stage. The KQL `print` operator returns a row without stored data, so ingestion is not a prerequisite.

```powershell
$Query = 'print LabTest="AMPLS connectivity", TestedAt=now()'

foreach ($entry in $WorkspaceIds.GetEnumerator()) {
    Write-Host "`nTesting $($entry.Key) at $([DateTime]::UtcNow.ToString('o'))"
    try {
        $result = Invoke-AzOperationalInsightsQuery `
            -WorkspaceId $entry.Value `
            -Query $Query `
            -ErrorAction Stop

        if ($result.Error) {
            throw ($result.Error | ConvertTo-Json -Depth 10)
        }
        $rows = @($result.Results)
        if ($rows.Count -ne 1 -or $rows[0].LabTest -ne "AMPLS connectivity") {
            throw "Query did not return the expected test row."
        }
        $rows | Format-Table
        Write-Host "$($entry.Key): PASS"
    }
    catch {
        Write-Error "$($entry.Key): FAIL - $($_.Exception.Message)" -ErrorAction Continue
        if ($_.ErrorDetails.Message) {
            Write-Host $_.ErrorDetails.Message
        }
    }
}
```

Record the stage, UTC timestamp, returned row, and full service error for each workspace. Do not log access tokens or passwords. An authentication/RBAC failure is not proof of network isolation; establish stage A before locking anything down.

### DNS and TCP checks

```powershell
Get-DnsClientServerAddress -AddressFamily IPv4
Resolve-DnsName "api.loganalytics.azure.com"
Resolve-DnsName "api.loganalytics.io"
Test-NetConnection "api.loganalytics.azure.com" -Port 443

Resolve-DnsName "api.loganalytics.azure.com" -Server $ResolverIp
Resolve-DnsName "$($WorkspaceIds.LAW1).ods.opinsights.azure.com" -Server $ResolverIp
```

The query service has shared endpoints; SDK/module versions may use either query hostname above. Check the hostname used by your client, and compare the returned addresses with the hub private endpoint's DNS configuration in Azure.

The workspace-specific `ods.opinsights.azure.com` hostname is an **ingestion** endpoint. Its DNS answer alone does not prove that queries or ingestion succeed. TCP 443 connectivity alone also does not prove workspace access.

## 3. Execute the stages

Make each infrastructure change in Terraform, not just in the portal, to avoid configuration drift. On the machine managing Terraform, review and apply a fresh plan at every stage:

```powershell
terraform validate
terraform plan -out lab.tfplan
terraform apply lab.tfplan
```

Do not proceed if the plan includes unexpected replacements or unrelated changes. The existing mocked tests assert the initial baseline; they are not live stage tests and some assertions will intentionally stop matching as this exercise progresses.

### Stage A: public-enabled baseline

Leave the deployed configuration unchanged. Both workspace queries must pass.

The VM should use Azure-provided DNS. The default query resolution should be public, while explicitly querying the hub resolver should return private endpoint addresses for the configured private query endpoint.

### Stage B: make LAW1 private-only, before fixing spoke DNS

In `azurerm_log_analytics_workspace.lab`, change:

```hcl
internet_ingestion_access_type = "Disabled"
internet_query_access_type     = "Disabled"
```

Apply and repeat both queries. LAW1 should fail over the public query path; LAW2 should still pass. This establishes that AMPLS membership without private DNS resolution is insufficient.

**Allow a few minutes for access to be completely blocked.** Public access restrictions take time to propagate after the Terraform apply completes, so LAW1 queries may initially still succeed. Retry after a few minutes before evaluating this stage.

### Stage C: configure the spoke to use the hub resolver

Add this argument to `azurerm_virtual_network.spoke`:

```hcl
dns_servers = [
  one(azurerm_private_dns_resolver_inbound_endpoint.hub.ip_configurations).private_ip_address
]
```

Keep the private DNS zones linked **only to the hub**. Do not add a NIC-level DNS override or an outbound resolver endpoint.

After applying, restart the VM from the Azure portal so it obtains the new DNS configuration. This disconnects Bastion temporarily. Reconnect and run:

```powershell
Clear-DnsClientCache
Get-DnsClientServerAddress -AddressFamily IPv4
Resolve-DnsName "api.loganalytics.azure.com"
Resolve-DnsName "api.loganalytics.io"
```

Verify the active NIC uses the resolver IP and the client's query hostname resolves to the hub private endpoint. Allow for DNS caching and Azure configuration propagation, then repeat both workspace queries.

**Both should pass.** Because query endpoints are shared, LAW2's query can also travel through the private endpoint. With AMPLS in Open mode, its public-enabled workspace remains accessible even though it is outside AMPLS. A private endpoint IP does not prove workspace membership.

### Stage D: lock LAW2 without associating it

In `azurerm_log_analytics_workspace.unlinked`, change:

```hcl
internet_ingestion_access_type = "Disabled"
internet_query_access_type     = "Disabled"
```

Do **not** add an AMPLS association yet. Apply and repeat the queries.

LAW1 should pass; LAW2 should fail. This demonstrates that private DNS and a shared private query endpoint are not sufficient to access a private-only workspace outside the scope.

### Stage E: associate LAW2 with the same AMPLS

Add the second scoped service:

```hcl
resource "azurerm_monitor_private_link_scoped_service" "second_workspace" {
  name                = azurerm_log_analytics_workspace.unlinked.name
  resource_group_name = azurerm_resource_group.lab.name
  scope_name          = azurerm_monitor_private_link_scope.lab.name
  linked_resource_id  = azurerm_log_analytics_workspace.unlinked.id
}
```

The resource label `unlinked` now describes its original role, not its final membership. Retain the label during this exercise to avoid unrelated Terraform address changes.

Use the **existing** AMPLS and hub private endpoint. Do not create another private endpoint, AMPLS, or duplicate DNS zones. After applying and allowing for propagation, clear the VM's DNS cache and repeat the queries. Both should pass while both workspaces reject public queries.

### Optional final isolation checks

- Set AMPLS `query_access_mode = "PrivateOnly"` after both workspaces are associated; both VM queries should still pass.
- From a client outside the private network, with public DNS resolution and an identity independently verified to have query permission, query both workspaces. Both should fail because public queries are disabled.
- Keep ingestion and query conclusions separate. AMPLS access modes do not by themselves enforce all Log Analytics ingestion isolation; see the access-mode documentation below.

## 4. Optional synthetic ingestion exercise

Only add ingestion after the query stages behave as expected. A modern Logs Ingestion API setup needs:

1. A custom table such as `LabConnectivity_CL` in each workspace.
2. A data collection rule (DCR) per workspace, defining the stream, schema, and destination.
3. A data collection endpoint (DCE) configured on the DCRs and associated with AMPLS for private ingestion. A DCE is required when using private link.
4. An ingestion identity, such as the VM managed identity, with **Monitoring Metrics Publisher** scoped to each DCR. Log Analytics Reader alone cannot ingest.
5. A script that obtains an Azure Monitor token and posts records to the DCE's ingestion endpoint using the target DCR immutable ID and stream.

Use fields such as `TimeGenerated`, `RunId`, `Stage`, and `Message`. Send a unique run ID to each workspace and query:

```kusto
LabConnectivity_CL
| where TimeGenerated > ago(1h)
| where RunId == "<run-id>"
| project TimeGenerated, RunId, Stage, Message
```

Allow for initial table provisioning and ingestion latency. Record HTTP acceptance separately from the later appearance of the record in queries. A successful ingestion response alone is not proof that the record reached the intended workspace.

This is an optional infrastructure extension, not a feature already provided by this lab. Do not install AMA just to send these synthetic records, and do not use workspace shared keys for this exercise.

## References

- [Azure Monitor private link design, shared query endpoints, and access modes](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-design)
- [Azure Monitor Logs query API](https://learn.microsoft.com/azure/azure-monitor/logs/api/overview)
- [Invoke-AzOperationalInsightsQuery](https://learn.microsoft.com/powershell/module/az.operationalinsights/invoke-azoperationalinsightsquery)
- [Logs Ingestion API and private-link DCE requirements](https://learn.microsoft.com/azure/azure-monitor/logs/logs-ingestion-api-overview)
