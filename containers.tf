resource "azurerm_storage_container" "test" {
  for_each = toset(["allowed", "restricted"])

  name                  = each.value
  storage_account_id    = azurerm_storage_account.data.id
  container_access_type = "private"
}
