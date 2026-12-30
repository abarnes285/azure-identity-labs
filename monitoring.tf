variable "enable_blob_read_monitoring" {
  description = "Create the Lab 3 workspace and collect reads from the data account's Blob service."
  type        = bool
  default     = false
  nullable    = false
}

resource "azurerm_log_analytics_workspace" "lab" {
  count = var.enable_blob_read_monitoring ? 1 : 0

  name                = "law-azid-${local.storage_suffix}"
  location            = azurerm_resource_group.lab.location
  resource_group_name = azurerm_resource_group.lab.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 0.1
  tags                = azurerm_resource_group.lab.tags
}

resource "azurerm_monitor_diagnostic_setting" "blob_reads" {
  count = var.enable_blob_read_monitoring ? 1 : 0

  name                       = "lab-blob-reads"
  target_resource_id         = "${azurerm_storage_account.data.id}/blobServices/default"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.lab[0].id

  enabled_log {
    category = "StorageRead"
  }
}
