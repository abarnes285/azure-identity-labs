resource "azurerm_storage_account" "function_host" {
  name                     = "stazidhost${substr(sha256(azurerm_resource_group.lab.id), 0, 8)}"
  resource_group_name      = azurerm_resource_group.lab.name
  location                 = azurerm_resource_group.lab.location
  account_kind             = "StorageV2"
  account_tier             = "Standard"
  account_replication_type = "LRS"
  access_tier              = "Hot"

  https_traffic_only_enabled      = true
  min_tls_version                 = "TLS1_2"
  allow_nested_items_to_be_public = false
  shared_access_key_enabled       = false

  tags = azurerm_resource_group.lab.tags
}
resource "azurerm_role_assignment" "function_host_blob_owner" {
  scope                = azurerm_storage_account.function_host.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = azurerm_user_assigned_identity.function_host.principal_id
  principal_type       = "ServicePrincipal"
}
