// Lab 9: the hub side of the VNet-to-VNet VPN, deployed into P1's resource group (rg-hubspoke-lab).
// Called as a module from lab9/vpn.bicep. vnet-hub and its GatewaySubnet (10.0.2.0/27) come from main.bicep.
targetScope = 'resourceGroup'

@description('Region (must match vnet-hub)')
param location string

@description('Tags for the gateway and its public IP')
param tags object

@description('Hub VPN gateway name')
param gatewayName string = 'vgw-hub'

resource hubVnet 'Microsoft.Network/virtualNetworks@2024-05-01' existing = {
  name: 'vnet-hub'
}

resource gatewaySubnet 'Microsoft.Network/virtualNetworks/subnets@2024-05-01' existing = {
  parent: hubVnet
  name: 'GatewaySubnet'
}

// Standard, static, zone-redundant: what a new Basic gateway now requires (Basic public IPs are retired).
resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-${gatewayName}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
    tier: 'Regional'
  }
  zones: [
    '1'
    '2'
    '3'
  ]
  properties: {
    publicIPAllocationMethod: 'Static'
    publicIPAddressVersion: 'IPv4'
    idleTimeoutInMinutes: 4
  }
}

// Basic SKU: cheapest VPN gateway ($0.036/h East US). No BGP, no active-active, no gateway transit.
resource gateway 'Microsoft.Network/virtualNetworkGateways@2024-05-01' = {
  name: gatewayName
  location: location
  tags: tags
  properties: {
    gatewayType: 'Vpn'
    vpnType: 'RouteBased'
    vpnGatewayGeneration: 'Generation1'
    sku: {
      name: 'Basic'
      tier: 'Basic'
    }
    enableBgp: false
    activeActive: false
    ipConfigurations: [
      {
        name: 'vnetGatewayConfig0'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          subnet: {
            id: gatewaySubnet.id
          }
          publicIPAddress: {
            id: pip.id
          }
        }
      }
    ]
  }
}

output gatewayId string = gateway.id
