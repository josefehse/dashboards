# ABAC Basics

Azure Monitor's Granular RBAC extends traditional role-based access control with **Attribute-Based Access Control (ABAC) conditions**. Instead of granting blanket read access to an entire workspace, you can restrict access to:

- A **specific table** (e.g., `CommonSecurityLog`)
- **Specific rows** within that table, filtered by a column value (e.g., `DeviceVendor = "Check Point"`)

Reference: <https://learn.microsoft.com/en-us/azure/azure-monitor/logs/granular-rbac-log-analytics>

This is the **"No access to data, except what is allowed"** strategy described in the [Microsoft documentation](https://learn.microsoft.com/en-us/azure/azure-monitor/logs/granular-rbac-use-case).

## How it works under the hood

When you assign a role like **Log Analytics Data Reader** with an ABAC condition, Azure evaluates the condition on every data read. The condition is expressed as:

```
(
  !(ActionMatches{'Microsoft.OperationalInsights/workspaces/tables/data/read'})
)
OR
(
  @Resource[...tables:name] StringEquals 'TableName'
  AND
  @Resource[...tables/record:ColumnName] ForAnyOfAnyValues:StringLikeIgnoreCase {'Value1', 'Value2'}
)
```

This means: *"Allow data reads **only** when the table and column value match the condition."*

## EntraID User and Group

![alt text](image.png)

![alt text](image-1.png)

## Resource Permissions

![alt text](image-2.png)

![alt text](image-3.png)

![alt text](image-4.png)

## Testing

- Normal Results - Admin (all content)

![alt text](image-5.png)

- Restricted User Results

![alt text](image-6.png)

