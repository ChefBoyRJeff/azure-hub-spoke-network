# Deploy, check and tear down the network

[Back to the README](../../README.md)

How I deploy the Lab 1 network, check that Azure still matches the code, and remove it. The lab pages have their own build and teardown steps: [Lab 2](../labs/portal-to-code.md#rebuilding-it), [Lab 3](../labs/load-balancer-and-bastion.md#teardown-and-cost), [Lab 5](../labs/dns.md#teardown-and-cost), [Lab 9](../labs/vpn.md#teardown-and-cost).

## Before deploying anything
Two guardrails were in place before the first deployment:
- A budget of $10 a month with alerts at 50% and 80% of actual spend and 100% of forecast. A budget only sends e-mail; it doesn't stop anything.
- The built-in policy *Not allowed resource types*, assigned at subscription scope as "Block costly lab resources". It denies VPN gateways, Azure Firewall, Bastion, NAT gateways, Application Gateway, ExpressRoute, DDoS protection plans and virtual hubs. I tested it by trying to create a NAT gateway, which failed with `RequestDisallowedByPolicy`.

Labs 3 and 9 needed a blocked type (Bastion, VPN gateways). Each used a Waiver exemption scoped to one resource group, set to expire after 24 hours, and deleted at teardown. The policy stays on everywhere else, and an exemption I forget expires on its own.

## Deploy
You need an Azure subscription, the Azure CLI and Bicep (`az bicep install`). On my PC, `az login` needs `--tenant` with my lab tenant, because another tenant I'm a member of blocks CLI sign-in with Conditional Access.

```powershell
az login
az group create --name rg-hubspoke-lab --location eastus
az deployment group what-if --resource-group rg-hubspoke-lab --template-file main.bicep
az deployment group create --resource-group rg-hubspoke-lab --template-file main.bicep
```

Always read the what-if before deploying. On a first deployment it should show only creates: three VNets, two NSGs, two route tables and four peerings.

## Check it
```powershell
# The hub has two Connected peerings; each spoke has one, to the hub only
az network vnet peering list -g rg-hubspoke-lab --vnet-name vnet-hub -o table
az network vnet peering list -g rg-hubspoke-lab --vnet-name vnet-spoke1 -o table
az network vnet peering list -g rg-hubspoke-lab --vnet-name vnet-spoke2 -o table

# NSG rule order: 100, 110, 115, 120, 3900, 4000
az network nsg rule list -g rg-hubspoke-lab --nsg-name nsg-spoke1-workload -o table

# The spoke module runs as nested deployments
az deployment group list -g rg-hubspoke-lab -o table
```

## Check that Azure still matches the code
Run what-if against the deployed group. Nothing is deployed:

```powershell
az deployment group what-if --resource-group rg-hubspoke-lab --template-file main.bicep
```

What a clean result looks like (11-08-2026 after Lab 9, and again on 12-09-2026, [evidence](../evidence/check-2026-12-09.txt)): no creates or deletes, NoChange 4 (both NSGs and both route tables) and Modify 7. Every Modify line is known noise:
- The peerings: read-only properties Azure reports but the template can't set (`peeringSyncLevel`, `remoteAddressSpace`, `remoteVirtualNetworkAddressSpace`, `peerCompleteVnets`, `doNotVerifyRemoteGateways`). What-if shows them as "Delete" because the template doesn't declare them; deploying doesn't remove anything.
- The VNets: the peering list, and the storage service endpoint's `locations`, where Azure added `westus` and `westus3` on its own.

Anything else, especially a create, a delete or an NSG change, means someone changed the network outside the code. Compare each what-if with the previous one: that's how the real change stands out from the noise.

## Tear down
```powershell
az resource list -g rg-hubspoke-lab -o table     # look before deleting
az group delete --name rg-hubspoke-lab --yes
```

Lab 1 costs nothing while it sits there (VNets, subnets, NSGs, route tables and idle peering are free), so I keep it deployed for the other labs and projects that build on it. Before deleting it, check that nothing else peers into it: in Lab 2's teardown I listed every peering first ([evidence](../evidence/teardown-lab2-2026-11-01.txt)).
