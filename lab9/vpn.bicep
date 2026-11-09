// Project 1, Lab 9: VNet-to-VNet VPN between P1's hub and a simulated branch site, as code.
// Built with the CLI and the portal first (docs/evidence/lab9-01 and lab9-02), then codified to match what Azure
// stored. Acceptance: what-if against the live resources reports no real drift (lab9-04).
//
// Deploy to the branch resource group; the hub gateway is a module scoped to rg-hubspoke-lab:
//   az deployment group what-if -g rg-vpn-branch -f lab9/vpn.bicep -p sharedKey=<from a secret store>
//
// Prerequisite: deny-costly-resources blocks virtualNetworkGateways, so each resource group needs a temporary
// policy exemption first (lab9-01 section 5). Not managed here: the exemptions and the two test VMs.
targetScope = 'resourceGroup'

@description('Region for the branch side (and the hub gateway). Same region as vnet-hub.')
param location string = resourceGroup().location

@description('Resource group that holds vnet-hub (P1)')
param hubResourceGroup string = 'rg-hubspoke-lab'

@description('Pre-shared key for both connections. Supply at deployment time; never commit it.')
@secure()
param sharedKey string

@description('Tags applied to every resource')
param tags object = {
  project: 'azure-hub-spoke-network'
  environment: 'lab'
  owner: 'jeff'
  costCenter: 'CC-1001'
  lab: 'lab9'
}

var branchAddressSpace = '10.90.0.0/16'
var branchSubnetPrefix = '10.90.1.0/24'
var branchGatewaySubnetPrefix = '10.90.255.0/27'

// ─── Hub gateway (module into P1's resource group) ──────────
module hub 'hub-gateway.bicep' = {
  name: 'lab9-hub-gateway'
  scope: resourceGroup(hubResourceGroup)
  params: {
    location: location
    tags: tags
  }
}

// ─── Branch network ─────────────────────────────────────────
resource nsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' = {
  name: 'nsg-branch'
  location: location
  tags: tags
  properties: {
    // Default rules only. AllowVnetInBound admits the hub because the VirtualNetwork tag includes address
    // spaces reachable through the VPN gateway.
    securityRules: []
  }
}

resource vnet 'Microsoft.Network/virtualNetworks@2024-05-01' = {
  name: 'vnet-branch'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        branchAddressSpace
      ]
    }
    privateEndpointVNetPolicies: 'Disabled'
    subnets: [
      {
        name: 'snet-branch'
        properties: {
          addressPrefix: branchSubnetPrefix
          networkSecurityGroup: {
            id: nsg.id
          }
          // Private subnet, like P1's: no implicit internet egress.
          defaultOutboundAccess: false
        }
      }
      {
        // The name is fixed by Azure; no NSG on a gateway subnet.
        name: 'GatewaySubnet'
        properties: {
          addressPrefix: branchGatewaySubnetPrefix
        }
      }
    ]
  }
}

resource pip 'Microsoft.Network/publicIPAddresses@2024-05-01' = {
  name: 'pip-vgw-branch'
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

resource gateway 'Microsoft.Network/virtualNetworkGateways@2024-05-01' = {
  name: 'vgw-branch'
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
            id: '${vnet.id}/subnets/GatewaySubnet'
          }
          publicIPAddress: {
            id: pip.id
          }
        }
      }
    ]
  }
}

// ─── Connections: one per direction, the same key on both ───
// The hub gateway ID is built from its name (a loop needs values known at the start of the deployment);
// dependsOn keeps the order: hub gateway first, then the connections.
var hubGatewayId = resourceId(hubResourceGroup, 'Microsoft.Network/virtualNetworkGateways', 'vgw-hub')
var connections = [
  {
    name: 'conn-hub-to-branch'
    hubFirst: true
  }
  {
    name: 'conn-branch-to-hub'
    hubFirst: false
  }
]

resource conns 'Microsoft.Network/connections@2024-05-01' = [for c in connections: {
  name: c.name
  location: location
  tags: tags
  dependsOn: [
    hub
  ]
  properties: {
    connectionType: 'Vnet2Vnet'
    virtualNetworkGateway1: {
      id: c.hubFirst ? hubGatewayId : gateway.id
      properties: {}
    }
    virtualNetworkGateway2: {
      id: c.hubFirst ? gateway.id : hubGatewayId
      properties: {}
    }
    sharedKey: sharedKey
    connectionProtocol: 'IKEv2'
    enableBgp: false
    useLocalAzureIpAddress: false
    usePolicyBasedTrafficSelectors: false
    dpdTimeoutSeconds: 45
    connectionMode: 'Default'
    routingWeight: 0
  }
}]

output branchGatewayId string = gateway.id
