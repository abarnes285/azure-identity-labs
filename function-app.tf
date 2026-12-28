resource "azurerm_storage_container" "deployment" {
  name                  = "function-deployment"
  storage_account_id    = azurerm_storage_account.function_host.id
  container_access_type = "private"
}
resource "azurerm_service_plan" "function" {
  name                = "asp-azure-identity-lab-flex"
  resource_group_name = azurerm_resource_group.lab.name
  location            = azurerm_resource_group.lab.location

  os_type  = "Linux"
  sku_name = "FC1"

  tags = azurerm_resource_group.lab.tags
}
resource "azurerm_function_app_flex_consumption" "lab" {
  name                = "func-azid-${substr(sha256(azurerm_resource_group.lab.id), 0, 8)}"
  resource_group_name = azurerm_resource_group.lab.name
  location            = azurerm_resource_group.lab.location
  service_plan_id     = azurerm_service_plan.function.id

  runtime_name           = "powershell"
  runtime_version        = "7.6"
  maximum_instance_count = 1
  instance_memory_in_mb  = 2048

  https_only                                     = true
  webdeploy_publish_basic_authentication_enabled = false

  storage_container_type            = "blobContainer"
  storage_container_endpoint        = "${azurerm_storage_account.function_host.primary_blob_endpoint}${azurerm_storage_container.deployment.name}"
  storage_authentication_type       = "UserAssignedIdentity"
  storage_user_assigned_identity_id = azurerm_user_assigned_identity.function_host.id

  identity {
    type         = "SystemAssigned, UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.function_host.id]
  }

  app_settings = {
    "LAB_DATA_STORAGE_ACCOUNT"         = azurerm_storage_account.data.name
    "AzureWebJobsStorage"              = ""
    "AzureWebJobsStorage__accountName" = azurerm_storage_account.function_host.name
    "AzureWebJobsStorage__credential"  = "managedidentity"
    "AzureWebJobsStorage__clientId"    = azurerm_user_assigned_identity.function_host.client_id
  }
  # Temporary workaround for recurring AzureRM host storage drift.
  lifecycle {
    ignore_changes = [
      app_settings["AzureWebJobsStorage"]
    ]
  }

  site_config {
    minimum_tls_version = "1.2"
  }

  tags = azurerm_resource_group.lab.tags

  depends_on = [
    azurerm_role_assignment.function_host_blob_owner
  ]
}
