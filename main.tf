resource "azurerm_resource_group" "lab" {
  name     = "rg-azure-identity-lab"
  location = "eastus"

  tags = {
    environment = "lab"
    project     = "azure-identity-lab"
  }
}
