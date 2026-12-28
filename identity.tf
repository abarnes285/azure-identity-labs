resource "azurerm_user_assigned_identity" "function_host" {
  name                = "id-azure-identity-lab-host"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  tags                = azurerm_resource_group.lab.tags
}
