# Key Vault API Version Migration Workbook

Azure Monitor workbook for finding Key Vault control-plane calls that use an API version earlier than `2026-02-01`, which retires on February 27, 2027.

## Features

- Multi-select subscription and Key Vault dropdowns
- Log Analytics workspace and time-range filters
- Green/red API migration summary by vault
- Explicit warnings when a vault lacks audit evidence
- Selected-vault inventory with observed audit-log coverage across an all-workspaces-by-default scope, plus access control, networking, purge protection, and soft-delete settings
- Retiring API version breakdown, trend, and request-level evidence with caller name, UPN, type, app/client ID, object ID, client info, and correlation ID
- Separate education tab covering API basics, diagnostics setup, limitations, and remediation
- Support for both `AzureDiagnostics` and resource-specific `AZKVAuditLogs` tables

## Files

| File | Description |
| --- | --- |
| `keyvaultapicalls.json` | Azure Workbook definition |

## Prerequisites

- Reader access to the selected subscriptions
- Log Analytics Reader access to the selected workspaces
- Key Vault audit diagnostic settings sending `AuditEvent` records to those workspaces

## Deployment

1. Open **Azure Portal → Monitor → Workbooks**.
2. Select **New**.
3. Open the **Advanced Editor** (`</>`).
4. Replace the workbook content with `keyvaultapicalls.json`.
5. Select **Apply**, then save the workbook.

## Important limitation

Audit logs are not backfilled. No matching record means the workbook has no evidence for the selected window; it does not prove that code, templates, SDKs, CLI scripts, or Terraform configurations are unaffected. Review source and deployment automation in addition to workbook telemetry.

## Reference

- [Update the Azure Key Vault API version you use](https://learn.microsoft.com/azure/key-vault/general/migrate-api-version)
- [Enable Key Vault logging](https://learn.microsoft.com/azure/key-vault/general/howto-logging)
