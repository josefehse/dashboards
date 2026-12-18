# Hub/spoke AMPLS Terraform lab

Standalone lab in **Canada East** by default: a peered hub and spoke, an Azure Monitor Private Link Scope (AMPLS), two Log Analytics workspaces, a hub Private DNS Resolver, and a Windows Server 2022 client in the spoke.

For concepts, DNS behavior, access controls, and links to the original Microsoft documentation, see [Understanding AMPLS](./AMPLS.md).

## Architecture

The diagram shows the Terraform baseline, before the staged changes in the testing guide. The workspaces and AMPLS are Azure services, not resources inside either VNet.

```mermaid
flowchart LR
    subgraph RG["Lab resource group - Canada East by default"]
        subgraph SPOKE["Spoke VNet - 10.51.0.0/16"]
            VM["Windows Server 2022 VM<br/>Standard_D2s_v5 - private NIC<br/>Clients: 10.51.1.0/24"]
            BASTION["Developer Bastion"]
        end
        subgraph HUB["Hub VNet - 10.50.0.0/16"]
            PE["AMPLS private endpoint<br/>PrivateEndpoints: 10.50.2.0/24"]
            RESOLVER["DNS Private Resolver<br/>Inbound: 10.50.3.4<br/>ResolverInbound: 10.50.3.0/28"]
        end
        ZONES["Five private DNS zones<br/>Linked only to hub"]
        SCOPE["AMPLS<br/>Query and ingestion: Open"]
        LAW1["LAW1 - associated<br/>Public access enabled"]
        LAW2["LAW2 - not associated<br/>Public access enabled"]
    end
    AZDNS["Azure-provided DNS<br/>Initial spoke DNS"]
    SPOKE <-->|"VNet peering"| HUB
    BASTION -->|"RDP"| VM
    VM -->|"Default DNS"| AZDNS
    VM -.->|"Explicit DNS test only"| RESOLVER
    RESOLVER -.->|"Resolves hub-linked zones"| ZONES
    PE -.->|"DNS zone group"| ZONES
    PE -->|"Private Link"| SCOPE
    SCOPE ---|"Scoped association"| LAW1
```

LAW2 is deliberately outside AMPLS initially. Both workspaces allow public access. The spoke does not use the hub resolver by default, despite peering; configuring that DNS path is part of the testing guide. Developer Bastion needs no dedicated Bastion subnet or public IP resource.

## Resources

- Hub VNet: `10.50.0.0/16` (`hub_address_prefix`)
  - `PrivateEndpoints`: `10.50.2.0/24`, hosting the AMPLS private endpoint
  - `ResolverInbound`: `10.50.3.0/28`, delegated to the Private DNS Resolver
  - Resolver inbound IP: `10.50.3.4`
- Spoke VNet: `10.51.0.0/16` (`spoke_address_prefix`)
  - `Clients`: `10.51.1.0/24`, hosting the VM
- Bidirectional hub/spoke VNet peering
- One AMPLS linked only to `law-ampls-<suffix>`
- A second workspace, `law-unlinked-<suffix>`, with no AMPLS association
- Five Azure Monitor private DNS zones linked **only to the hub**
- Windows Server 2022 Datacenter Azure Edition VM, `Standard_D2s_v5` by default (Dsv5 or later supported), with a private NIC and no public IP
- **Developer** Bastion attached directly to the spoke; no dedicated Bastion subnet or public IP resource

Both workspaces allow public ingestion/query, and AMPLS ingestion/query access modes are `Open` for comparison testing. Association with AMPLS does not make the linked workspace private-only. This baseline does not install Azure Monitor Agent or configure data collection.

## Testing

Follow the [workspace access testing guide](./TESTING.md) to prepare the Windows VM, query both workspaces, configure spoke DNS, and progressively test private-only access. The guide includes expected results, negative controls, and an optional synthetic ingestion exercise.

## DNS baseline

The spoke VNet and VM NIC use **Azure-provided DNS**, not the hub resolver. No private-zone links to the spoke, forwarding rulesets, or custom DNS servers are configured. Peering provides IP connectivity but does not propagate private DNS zone links. Therefore the VM initially uses public Azure Monitor resolution.

The hub resolver has an inbound endpoint only; outbound endpoints and forwarding rules are not needed to query the hub's linked private zones. From the VM, compare normal resolution with an explicit resolver query (substitute the linked workspace's Workspace ID GUID, not its ARM resource ID):

```powershell
Resolve-DnsName "<workspace-guid>.ods.opinsights.azure.com"
Resolve-DnsName "<workspace-guid>.ods.opinsights.azure.com" -Server "10.50.3.4"
```

Use `terraform output resolver_inbound_ip` if you customize the hub prefix. The second command should resolve the linked workspace through the hub private endpoint, without changing spoke DNS settings.

## Deploy

From this folder:

**Finish destroying the previous deployment before planning/applying this replacement.** Do not reuse the old saved plan; generate a fresh plan from the rebuilt configuration. Do not delete state while resources still exist.

```powershell
az login
az account set --subscription "<subscription ID>"
$env:TF_VAR_admin_password = Read-Host "Windows administrator password" -MaskInput
terraform init
terraform validate
terraform test
terraform plan -out lab.tfplan
terraform apply lab.tfplan
```

`terraform test` uses a mocked provider and does not deploy resources. Live deployment still depends on subscription permissions, regional VM capacity, and quota.

Use a strong, unique password; do not commit it. Terraform state and saved plans contain sensitive values, including the VM password: protect them and never commit them. The administrator username is `azureadmin`.

To connect, open the Windows VM in the Azure portal and select **Connect > Bastion**. [Developer Bastion](https://learn.microsoft.com/azure/bastion/bastion-sku-comparison) is free and supports Canada East, but permits one session at a time and cannot connect across VNet peering, which is why it is attached to the spoke. If you change regions, verify Developer SKU availability; there is no automatic paid-SKU fallback.

The VM, DNS resolver inbound endpoint, private endpoint, and workspace usage can incur charges. Run `terraform destroy` when finished and retain the state until cleanup completes.

## Recovering a partial deployment

If a private DNS VNet link fails with `Virtual network resource not found`, first verify that the referenced hub exists and has provisioning state `Succeeded`. If other zone links to the same hub succeeded, the error can be transient Azure control-plane visibility during initial creation; it does not by itself indicate an incorrect VNet ID.

Keep the existing state and generate a **new** plan, rather than destroying the lab or reusing the partially applied plan:

```powershell
terraform plan -out lab.tfplan
terraform apply lab.tfplan
```

Review the plan before applying: for a single missing DNS link, expect one addition and no changes or deletions. If the error repeats, inspect the failed link and Azure activity log before changing dependencies or adding delays. If Azure retained a link that is absent from state, reconcile/import that resource instead of deleting the VNet.
