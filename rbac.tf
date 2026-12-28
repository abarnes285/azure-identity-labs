data "azurerm_client_config" "current" {}

resource "azurerm_role_assignment" "operator_allowed" {
  scope                = azurerm_storage_container.test["allowed"].id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = data.azurerm_client_config.current.object_id
  principal_type       = "User"
}
