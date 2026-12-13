// AZ-104 gap session (12-11-2026): the network, VMs and storage that the gap tests run on.
// Resource group: rg-az104-gaps. Torn down the same day, except what the backup vault needs (see backup.bicep).
//
// Two VNets on purpose:
// - vnet-gaps-app: vm-web and vm-client for the application security group (ASG) test, and later the VM move.
//   A VM move must take its network with it, so nothing else lives in this VNet.
// - vnet-gaps-ops: vm-ops for VM insights and Azure Backup. It has a public IP for outbound only (the Azure
//   Monitor Agent must reach Azure Monitor); the NIC's NSG allows no inbound traffic from the internet.
targetScope = 'resourceGroup'

param location string = resourceGroup().location

@description('SSH public key (a throwaway key made by the build script; the VMs are only reached with Run Command)')
param sshPublicKey string

param adminUsername string = 'labadmin'

@description('B1s: Basv2 quota is 0 on this subscription (hub-spoke vms.bicep)')
param vmSize string = 'Standard_B1s'

@description('Zone 1: zone 2 is restricted for B1s on this subscription (gap-preflight 12-11-2026)')
param zone string = '1'

param tags object = {
  project: 'az104-gaps'
  environment: 'lab'
  owner: 'jeff'
  costCenter: 'CC-1001'
}

// ─── Application security groups ─────────────────────────────
resource asgWeb 'Microsoft.Network/applicationSecurityGroups@2026-01-01' = {
  name: 'asg-web'
  location: location
  tags: tags
}

resource asgClients 'Microsoft.Network/applicationSecurityGroups@2026-01-01' = {
  name: 'asg-clients'
  location: location
  tags: tags
}

// ─── NSG for the app subnet: rules written against ASGs, not IP addresses ────────
// Without rule 110, the default AllowVnetInBound (65000) would let any VM in the VNet reach port 8080.
resource nsgApp 'Microsoft.Network/networkSecurityGroups@2026-01-01' = {
  name: 'nsg-gaps-app'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'Allow-8080-Clients-To-Web'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceApplicationSecurityGroups: [
            {
              id: asgClients.id
            }
          ]
          sourcePortRange: '*'
          destinationApplicationSecurityGroups: [
            {
              id: asgWeb.id
            }
          ]
          destinationPortRange: '8080'
        }
      }
      {
        name: 'Deny-8080-Others-To-Web'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Deny'
          protocol: 'Tcp'
          sourceAddressPrefix: 'VirtualNetwork'
          sourcePortRange: '*'
          destinationApplicationSecurityGroups: [
            {
              id: asgWeb.id
            }
          ]
          destinationPortRange: '8080'
        }
      }
    ]
  }
}

// No custom rules: the default DenyAllInBound blocks the internet; outbound is allowed.
resource nsgOps 'Microsoft.Network/networkSecurityGroups@2026-01-01' = {
  name: 'nsg-gaps-ops'
  location: location
  tags: tags
}

resource vnetApp 'Microsoft.Network/virtualNetworks@2026-01-01' = {
  name: 'vnet-gaps-app'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.60.0.0/24'
      ]
    }
    privateEndpointVNetPolicies: 'Disabled'
    subnets: [
      {
        name: 'snet-app'
        properties: {
          addressPrefix: '10.60.0.0/26'
          defaultOutboundAccess: false
          networkSecurityGroup: {
            id: nsgApp.id
          }
        }
      }
    ]
  }
}

resource vnetOps 'Microsoft.Network/virtualNetworks@2026-01-01' = {
  name: 'vnet-gaps-ops'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.61.0.0/24'
      ]
    }
    privateEndpointVNetPolicies: 'Disabled'
    subnets: [
      {
        name: 'snet-ops'
        properties: {
          addressPrefix: '10.61.0.0/26'
          defaultOutboundAccess: false
        }
      }
    ]
  }
}

resource pipOps 'Microsoft.Network/publicIPAddresses@2026-01-01' = {
  name: 'pip-vm-ops'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  zones: [
    zone
  ]
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
  }
}

var appSubnetId = resourceId('Microsoft.Network/virtualNetworks/subnets', 'vnet-gaps-app', 'snet-app')
var opsSubnetId = resourceId('Microsoft.Network/virtualNetworks/subnets', 'vnet-gaps-ops', 'snet-ops')

var vms = [
  {
    name: 'vm-web'
    subnetId: appSubnetId
    ip: '10.60.0.4'
    asgs: [
      {
        id: asgWeb.id
      }
    ]
    publicIpId: ''
    nsgId: ''
  }
  {
    name: 'vm-client'
    subnetId: appSubnetId
    ip: '10.60.0.5'
    asgs: [
      {
        id: asgClients.id
      }
    ]
    publicIpId: ''
    nsgId: ''
  }
  {
    name: 'vm-ops'
    subnetId: opsSubnetId
    ip: '10.61.0.4'
    asgs: []
    publicIpId: pipOps.id
    nsgId: nsgOps.id
  }
]

resource nics 'Microsoft.Network/networkInterfaces@2026-01-01' = [for vm in vms: {
  name: 'nic-${vm.name}'
  location: location
  tags: tags
  // The subnet IDs are computed, so the dependency on the VNets is stated here.
  dependsOn: [
    vnetApp
    vnetOps
  ]
  properties: {
    networkSecurityGroup: empty(vm.nsgId) ? null : {
      id: vm.nsgId
    }
    ipConfigurations: [
      {
        name: 'ipconfig1'
        properties: {
          subnet: {
            id: vm.subnetId
          }
          privateIPAllocationMethod: 'Static'
          privateIPAddress: vm.ip
          applicationSecurityGroups: vm.asgs
          publicIPAddress: empty(vm.publicIpId) ? null : {
            id: vm.publicIpId
          }
        }
      }
    ]
  }
}]

resource virtualMachines 'Microsoft.Compute/virtualMachines@2024-11-01' = [for (vm, i) in vms: {
  name: vm.name
  location: location
  tags: tags
  zones: [
    zone
  ]
  // The Azure Monitor Agent signs in with the VM's managed identity (only vm-ops gets the agent, but all
  // three get the identity so the VMs are identical apart from their network).
  identity: {
    type: 'SystemAssigned'
  }
  properties: {
    hardwareProfile: {
      vmSize: vmSize
    }
    storageProfile: {
      imageReference: {
        publisher: 'Canonical'
        offer: 'ubuntu-24_04-lts'
        sku: 'server'
        version: 'latest'
      }
      osDisk: {
        name: 'osdisk-${vm.name}'
        createOption: 'FromImage'
        deleteOption: 'Delete'
        managedDisk: {
          storageAccountType: 'StandardSSD_LRS'
        }
      }
    }
    osProfile: {
      computerName: vm.name
      adminUsername: adminUsername
      linuxConfiguration: {
        disablePasswordAuthentication: true
        ssh: {
          publicKeys: [
            {
              path: '/home/${adminUsername}/.ssh/authorized_keys'
              keyData: sshPublicKey
            }
          ]
        }
      }
    }
    networkProfile: {
      networkInterfaces: [
        {
          id: nics[i].id
          properties: {
            primary: true
            deleteOption: 'Delete'
          }
        }
      ]
    }
    diagnosticsProfile: {
      bootDiagnostics: {
        enabled: true
      }
    }
  }
}]

// ─── Storage: Azure Files (identity-based access test) and the App Service backup container ────────
resource storage 'Microsoft.Storage/storageAccounts@2025-06-01' = {
  name: 'stgaps${uniqueString(resourceGroup().id)}'
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    name: 'Standard_LRS'
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    allowBlobPublicAccess: false
    supportsHttpsTrafficOnly: true
    // App Service custom backups need a SAS URL, and SAS needs shared key (Microsoft Learn: manage-backup).
    allowSharedKeyAccess: true
    accessTier: 'Hot'
  }
}

resource fileServices 'Microsoft.Storage/storageAccounts/fileServices@2025-06-01' = {
  parent: storage
  name: 'default'
}

resource share 'Microsoft.Storage/storageAccounts/fileServices/shares@2025-06-01' = {
  parent: fileServices
  name: 'share-gaps'
  properties: {
    shareQuota: 1
    accessTier: 'TransactionOptimized'
  }
}

resource blobServices 'Microsoft.Storage/storageAccounts/blobServices@2025-06-01' = {
  parent: storage
  name: 'default'
}

resource backupContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-06-01' = {
  parent: blobServices
  name: 'webapp-backups'
  properties: {
    publicAccess: 'None'
  }
}

output storageAccountName string = storage.name
output vmOpsId string = virtualMachines[2].id
output asgWebId string = asgWeb.id
output asgClientsId string = asgClients.id
