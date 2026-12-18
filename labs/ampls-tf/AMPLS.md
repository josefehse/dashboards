# Understanding Azure Monitor Private Link Scope (AMPLS)

This guide explains the networking concepts exercised by this lab. It describes the Terraform baseline, not a live inventory: if you have followed the stages in [TESTING.md](./TESTING.md), your current DNS settings and workspace access restrictions may differ.

## 1. What AMPLS does

An **Azure Monitor Private Link Scope** groups Azure Monitor resources that you want to make accessible through Azure Private Link. Instead of creating a separate private endpoint for every Log Analytics workspace, you create a private endpoint connected to a scope and associate the workspaces with that scope.

The resulting private path lets clients reach Azure Monitor through private IP addresses in your VNet. With appropriate DNS, routing, workspace network restrictions, and authorization, you can query and ingest data without exposing those operations through public endpoints.

AMPLS can include Log Analytics workspaces, Application Insights components, and data collection endpoints (DCEs). This lab starts with Log Analytics workspaces only.

**AMPLS is not:**

- A workspace or a separate store of monitoring data.
- A VM, DNS server, firewall, or network router.
- An identity or an RBAC role assignment.
- A switch that automatically disables a workspace's public access.
- A replacement for DNS configuration or connectivity between networks.
- A guarantee that every Azure Monitor feature or ingestion path uses private link.

Sources: [Azure Monitor private link overview](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-security) and [Private Link overview](https://learn.microsoft.com/azure/private-link/private-link-overview).

## 2. Components and responsibilities

| Component | Responsibility | In this lab |
| --- | --- | --- |
| AMPLS | Defines associated monitoring resources and private-link access modes | One scope, with Open query and ingestion modes initially |
| Scoped resource association | Connects a monitoring resource to the scope | LAW1 associated; LAW2 initially outside the scope |
| Private endpoint | Provides private network entry points to Azure Monitor | `pep-ampls` in the hub's `PrivateEndpoints` subnet |
| Private DNS zones and records | Resolve Azure Monitor service hostnames to private endpoint IPs | Five zones, linked only to the hub |
| DNS zone group | Integrates the private endpoint with the private DNS zones | References all five zones |
| DNS Private Resolver | Answers DNS queries using Azure DNS and the hub's linked private zones | Hub inbound endpoint at `10.50.3.4` by default |
| VNet peering | Provides direct IP connectivity between the spoke and hub | Bidirectional hub/spoke peering |
| Workspace public-access settings | Allow or deny public ingestion and queries for a particular workspace | Both enabled initially |
| Entra ID and RBAC | Authenticate the caller and authorize operations | Test identity configured separately |

The workspace itself is **not deployed inside the hub subnet**. The private endpoint is the network interface to the service; the workspace remains an Azure-managed service.

An AMPLS private endpoint can use **multiple private IP addresses** for its service endpoints. Do not assume that one private endpoint resource means one IP or one DNS record. Inspect the endpoint's DNS configuration for the actual addresses.

Source: [Configure private link for Azure Monitor](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-configure).

## 3. How a private query works

With the spoke configured to use the hub resolver, a typical query follows this sequence:

1. The client authenticates with Microsoft Entra ID and obtains an access token.
2. The query client uses the normal Azure Monitor Logs query hostname and the target workspace's Workspace ID GUID.
3. DNS resolves the query hostname through the configured DNS chain to private endpoint IPs. The hub's linked private zones provide the private records.
4. The VM reaches those IPs across VNet peering.
5. Azure Monitor evaluates the private-link context, scope access mode, target workspace network settings, and the caller's permissions.
6. If all applicable checks succeed, the service executes the query against the requested workspace and returns results.

This is a conceptual sequence, not a specification of internal service validation order. Applications continue to use supported service hostnames, HTTPS, and normal authorization; do not replace the hostname with a private IP in the query URL.

The DNS resolver handles **name resolution only**. Query traffic does not flow through the resolver. After DNS returns an address, the VM connects directly to the private endpoint over the network.

Sources: [Private link basic concepts](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-security#basic-concepts), [Logs query API](https://learn.microsoft.com/azure/azure-monitor/logs/api/overview), and [DNS Private Resolver inbound endpoints](https://learn.microsoft.com/azure/dns/private-resolver-endpoints-rulesets#inbound-endpoints).

## 4. Why shared query endpoints matter

Azure Monitor uses both shared and resource-specific endpoints:

| Operation | Endpoint characteristic | Consequence |
| --- | --- | --- |
| Log Analytics queries | Shared across workspaces | Private DNS for the query endpoint affects queries to multiple workspaces, not just LAW1 |
| Workspace-specific Log Analytics ingestion | Resource-specific | Private mappings are associated with particular workspaces |
| DCE ingestion and configuration | Resource-specific | The DCE needs its own private-link configuration and scope association |
| Application Insights ingestion | Shared endpoints | DNS changes can affect other applications using those endpoints |

For example, after the spoke uses the hub resolver, queries to both LAW1 and LAW2 can reach the same private query endpoint. That does **not** mean both workspaces belong to AMPLS.

With AMPLS query mode Open:

- Associated LAW1 can be queried through private link, subject to authorization.
- Unassociated LAW2 can still be queried through that shared endpoint if LAW2 permits public queries and the caller has permission.
- If LAW2 disables public queries but remains unassociated, it should fail.
- Adding LAW2 to the scope makes private-only access possible without another private endpoint.

This is why a private DNS answer alone cannot prove that a workspace is private-only or associated with the scope.

Source: [Shared global and regional endpoints](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-security#shared-global-and-regional-endpoints).

## 5. Two different sets of access controls

### AMPLS access modes: what the connected network can reach

AMPLS has separate `query_access_mode` and `ingestion_access_mode` settings. Defaults can also be overridden for individual private endpoint connections.

| Mode | General behavior |
| --- | --- |
| `Open` | Allows access through the scope to associated resources and to resources outside the scope when those resources permit public access |
| `PrivateOnly` | Restricts the private-link path to resources associated with the scope |

Open is useful for gradual onboarding. PrivateOnly is useful after all required resources are associated, but can break access to other monitoring resources used by clients sharing the same DNS.

**Important ingestion exception:** Microsoft documents that resource-specific Log Analytics ingestion does not adhere to AMPLS access modes. Do not rely on `ingestion_access_mode = "PrivateOnly"` as a complete outbound exfiltration control. Where required, use network egress controls to block public ingestion destinations as well.

### Workspace settings: how that workspace accepts traffic

Each workspace independently controls public ingestion and public queries:

| Terraform argument | Meaning |
| --- | --- |
| `internet_query_access_type` | Whether the workspace accepts queries from public networks |
| `internet_ingestion_access_type` | Whether the workspace accepts ingestion from public networks for the applicable ingestion paths |

Use `"Disabled"` to block the relevant public path. Association with AMPLS does not change these values automatically.

For a private-only query scenario, configure all of the following:

1. Associate the workspace with the intended scope.
2. Establish and approve the scope's private endpoint connection.
3. Resolve the service hostname to the appropriate private endpoint IPs.
4. Provide a usable network path to those IPs.
5. Disable public query access on the workspace.
6. Grant the caller the required query permissions.

Changing AMPLS to PrivateOnly is **not** a substitute for step 5: scope access modes and workspace public-access settings control different things.

Access restrictions can take a few minutes to propagate after an update completes. Test again after propagation before concluding that a successful public query means the configuration is ineffective.

Source: [Access modes and resource network access](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-design#access-modes).

## 6. DNS in this hub/spoke lab

### The five private zones

| Zone | Purpose |
| --- | --- |
| `privatelink.monitor.azure.com` | Shared Azure Monitor endpoints, including query APIs, plus DCE endpoints when configured |
| `privatelink.oms.opinsights.azure.com` | Workspace-specific Log Analytics service/agent endpoint mappings |
| `privatelink.ods.opinsights.azure.com` | Workspace-specific Log Analytics ingestion mappings |
| `privatelink.agentsvc.azure-automation.net` | Workspace-specific agent service endpoints |
| `privatelink.blob.core.windows.net` | Azure Monitor agent solution-pack storage connectivity; not all Azure Storage accounts |

The zones do not imply that this lab deploys every service they can support. For example, the baseline has no Application Insights resource, DCE, or agent.

Let the private endpoint integration manage the applicable records. Do not invent private IP mappings or prepopulate empty records. An authoritative private zone can override public resolution; missing private records must not be assumed to fall back to public DNS.

### Initial configuration

- The zones are linked only to the hub VNet.
- The hub resolver's inbound endpoint resolves those linked zones.
- The spoke VM uses Azure-provided DNS.
- Peering gives the VM IP connectivity to the hub but does not propagate DNS zone links or select the hub resolver automatically.

Consequently, normal VM queries initially use public query resolution. An explicit `Resolve-DnsName ... -Server 10.50.3.4` can inspect the hub's private resolution without changing the VM's DNS settings.

### Configuration during the test

Stage C in [TESTING.md](./TESTING.md) configures the spoke VNet to use the hub resolver inbound IP. No private-zone link to the spoke is needed in this design: the resolver resolves in the hub context.

An outbound resolver endpoint and forwarding ruleset are unnecessary for this direct inbound-resolution pattern. Those components support other patterns, such as forwarding selected namespaces to custom DNS servers.

After changing VNet DNS, ensure the VM receives the new settings, clear cached answers, and verify the actual DNS server and query endpoint addresses. The runbook restarts the VM to obtain the updated network configuration.

Sources: [Review endpoint DNS settings](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-configure#review-endpoints-dns-settings), [Private endpoint DNS configuration](https://learn.microsoft.com/azure/private-link/private-endpoint-dns), and [Resolver endpoints and rulesets](https://learn.microsoft.com/azure/dns/private-resolver-endpoints-rulesets).

## 7. Why this design uses one scope in the hub

Networks sharing Azure Monitor DNS should generally use a single AMPLS and a reachable private endpoint. Multiple scopes and private endpoints sharing the same DNS namespaces can overwrite shared endpoint mappings and send clients to unreachable or unintended endpoints.

This lab therefore uses:

- One hub private endpoint serving the peered spoke.
- One AMPLS, initially associated with LAW1.
- One set of private DNS zones.
- A second workspace that can be added to the same scope later.

Isolated networks can use separate scopes and DNS designs, but require deliberate separation. Do not duplicate scopes per spoke while sharing the same private DNS without reviewing the documented constraints.

Source: [Plan by network topology](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-design#plan-by-network-topology).

## 8. Queries and ingestion are separate tests

### Queries

Use a supported Logs query client, such as `Invoke-AzOperationalInsightsQuery`, with an authorized identity. A query like the following needs no stored records:

```kusto
print LabTest="AMPLS connectivity", TestedAt=now()
```

The Workspace ID GUID (`CustomerId` in `Get-AzOperationalInsightsWorkspace`) identifies the query target. It is not the workspace's ARM resource ID.

### Synthetic ingestion

For the Logs Ingestion API, configure a destination table, a DCR describing the stream and destination, and an ingestion identity authorized on the DCR. Private-link ingestion requires a DCE; associate it with AMPLS and configure the DCR/client to use it.

Log Analytics Reader query permissions do not authorize ingestion. Monitoring Metrics Publisher scoped to the DCR is the documented built-in role for this ingestion scenario.

Test HTTP acceptance and subsequent retrieval of a unique record separately. Neither query success nor an ingestion DNS answer demonstrates end-to-end private ingestion.

The baseline deploys none of this ingestion infrastructure. See the [optional ingestion exercise](./TESTING.md#4-optional-synthetic-ingestion-exercise) before extending it.

Sources: [Logs query API](https://learn.microsoft.com/azure/azure-monitor/logs/api/overview) and [Logs Ingestion API](https://learn.microsoft.com/azure/azure-monitor/logs/logs-ingestion-api-overview).

## 9. Boundaries, limitations, and troubleshooting

- **Authentication still applies.** Private link does not grant data access, remove TLS, or eliminate Entra authentication dependencies.
- **Control plane is different.** Being able to list a workspace through Azure Resource Manager does not prove that Logs data-plane queries work. Queries sent through Resource Manager cannot use Azure Monitor private link and require public query access.
- **Portal access is not a network bypass.** Query experiences running from an external browser can fail when public queries are disabled. Use the VM to test the intended private path.
- **Diagnostic settings are an exception.** Azure resource diagnostic logs sent to a workspace use a secure Microsoft channel and are not governed by these public-ingestion restrictions in the same way as client ingestion.
- **Other Monitor products differ.** An Azure Monitor workspace for Prometheus is not a Log Analytics workspace; do not assume its private-query setup is identical.
- **Private connectivity is not complete egress isolation.** The baseline has no firewall enforcing an outbound allowlist and intentionally starts with public workspace access enabled.
- **Provisioning is not an end-to-end test.** A succeeded private endpoint or DNS link does not prove DNS, routing, authorization, and workspace restrictions all work together.
- **Limits and pricing evolve.** Check the official [AMPLS limits](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-design#ampls-limits), [Private Link pricing](https://azure.microsoft.com/pricing/details/private-link/), and [DNS pricing](https://azure.microsoft.com/pricing/details/dns/) before expanding the lab.

When diagnosing a failure, collect evidence in this order:

1. Confirm the intended workspace, scope membership, and public-access settings.
2. Confirm the VM's DNS servers and the actual query hostname's resolved IPs.
3. Compare those IPs with the hub private endpoint's DNS configuration.
4. Verify network reachability, including peering and any effective security rules.
5. Run an authenticated query and preserve the service error and UTC timestamp.
6. Allow for DNS caching, RBAC propagation, and network-setting propagation before retesting.

A DNS lookup or TCP 443 test is useful evidence, but only the authenticated query with the expected result validates query access.

For commands, expected pass/fail results, and the staged transition to two private-only workspaces, follow [TESTING.md](./TESTING.md).

## Original Microsoft documentation

1. [Use Azure Private Link to connect networks to Azure Monitor](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-security)
2. [Design Azure Monitor Private Link configuration](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-design)
3. [Configure private link for Azure Monitor](https://learn.microsoft.com/azure/azure-monitor/fundamentals/private-link-configure)
4. [Azure private endpoint DNS configuration](https://learn.microsoft.com/azure/private-link/private-endpoint-dns)
5. [Azure DNS Private Resolver endpoints and rulesets](https://learn.microsoft.com/azure/dns/private-resolver-endpoints-rulesets)
6. [Azure Monitor Logs query API](https://learn.microsoft.com/azure/azure-monitor/logs/api/overview)
7. [Logs Ingestion API in Azure Monitor](https://learn.microsoft.com/azure/azure-monitor/logs/logs-ingestion-api-overview)
