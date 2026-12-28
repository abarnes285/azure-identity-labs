resource "azurerm_role_assignment" "function_allowed_reader" {
  scope                = azurerm_storage_container.test["allowed"].id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = azurerm_function_app_flex_consumption.lab.identity[0].principal_id
  principal_type       = "ServicePrincipal"
}
