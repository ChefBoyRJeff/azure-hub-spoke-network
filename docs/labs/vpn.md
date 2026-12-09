# Lab 9: VNet-to-VNet VPN

[Back to the README](../../README.md)

11-08-2026 · Status: completed, verified, torn down the same evening (the gateways existed for about 1 h 25 min) · Resource groups: `rg-vpn-branch` (branch site, test VMs, connections) and `vgw-hub` in `rg-hubspoke-lab`

## Why I did it

Hybrid connectivity was the networking area the earlier labs skipped. Lab 1 reserved a `GatewaySubnet` in the hub, but nothing used it. A VPN gateway is how a hub connects to another site, such as an office or another region. A VNet-to-VNet connection uses the same IPsec/IKE tunnel as a site-to-site VPN, so it practices the same parts without on-premises hardware: gateways, a shared key, connection status, and routes learned from the gateway.

Gateways bill by the hour, and the subscription's policy blocks them. So the lab was designed to be built, tested and torn down in one sitting.

## Architecture

```mermaid
flowchart LR
  subgraph HUB["vnet-hub · 10.0.0.0/16 (rg-hubspoke-lab)"]
    HV["vm-hub-test 10.0.1.10<br/>snet-shared"]
    HG["vgw-hub · Basic<br/>GatewaySubnet 10.0.2.0/27"]
  end
  subgraph BR["vnet-branch · 10.90.0.0/16 (rg-vpn-branch)"]
    BV["vm-branch-test 10.90.1.10<br/>snet-branch (private)"]
    BG["vgw-branch · Basic<br/>GatewaySubnet 10.90.255.0/27"]
  end
  S["vnet-spoke1 / vnet-spoke2<br/>(peered to the hub)"]
  HG <-->|"IPsec IKEv2 · conn-hub-to-branch + conn-branch-to-hub · one shared key"| BG
  HV --- HG
  BV --- BG
  S -.->|"no route to the branch: no gateway transit"| HUB
```

| Design choice | Alternative | Reason |
|---|---|---|
| Basic gateway SKU, $0.036/h (Azure Retail Prices API, East US) | VpnGw1 $0.19/h, VpnGw1AZ $0.21/h | Cheapest SKU that supports a route-based VNet-to-VNet connection. Trade-offs: no BGP, no active-active, no gateway transit, and it can only be created with the CLI or PowerShell |
| Standard, static, zone-redundant public IPs | Basic public IPs | Basic public IPs are retired. Current docs require Standard static for a new Basic gateway |
| VNet-to-VNet connection type | Site-to-site with local network gateways | Azure fills in each side's address space. The trade-off: only each VNet's own address space is exchanged |
| Branch in its own resource group; both test VMs there too (the hub VM's NIC just sits in the hub subnet) | Everything in `rg-hubspoke-lab` | Teardown is one resource group plus the hub gateway and its public IP |
| 24-hour Waiver exemption per resource group | Turning the policy off | The guardrail stays on everywhere else, and the exemption expires on its own if teardown is forgotten |
| Gateways built with the CLI; the connection created in the portal (bidirectional) | All CLI | Basic gateways aren't offered in the portal. The connection gave portal practice; the key I typed there was replaced in the incident |

## Results

| Test | Prediction | Result |
|---|---|---|
| Create `vgw-hub` before the exemption | Refused | `RequestDisallowedByPolicy` |
| Both gateways after the exemption | Accepted; 25–45 min | Both `Succeeded` in under 34 min |
| Connection status | Connected within 10 min | About 6 min |
| Effective routes | Hub gets `10.90.0.0/16 -> VirtualNetworkGateway`; branch gets only `10.0.0.0/16` | Next hops `10.0.2.5` / `10.90.255.4` (gateway instances); spoke ranges not sent to the branch |
| Traffic | Ping and HTTP both ways | Ping about 4.7 ms, HTTP 200 |
| Inside the guest | (not predicted) | `ip route get 10.90.1.10` -> `via 10.0.1.1`, the subnet gateway. The VPN routing happens in Azure's network, not in the OS |
| Connection byte counters | Both > 0 | Not as predicted: Partly: they lag, and only `conn-branch-to-hub` counted the traffic (1,280 / 1,546 bytes), matching the gateway's `TunnelIngressBytes` / `TunnelEgressBytes` metrics |
| Gateway transit on a Basic gateway | Refused | Not as predicted: Accepted (see below) |
| Code vs. live | No real drift | No creates or deletes; every Modify line is read-only state or a stored default |
| Teardown | Nothing left; P1 what-if back to baseline | 0 gateways, connections, public IPs and exemptions; P1 what-if `Modify=7, NoChange=4`, the same as after Lab 3 |

## Incident: shared-key mismatch

Change. At 18:24:09, the key on `conn-branch-to-hub` was replaced with a new random value. `conn-hub-to-branch` kept the old one.

Symptom timeline:

| Time after the change | Observation |
|---|---|
| 0 s | Keys differ (compared by SHA-256 hash; neither key was ever displayed). Both connections still show Connected |
| 172 s | `conn-branch-to-hub`: NotConnected |
| 219 s | `conn-hub-to-branch`: NotConnected |
| Test | Hub -> branch: ping 0/3; HTTP `000` after a 5-second timeout |

Diagnosis:

| Check | Result | What it rules out |
|---|---|---|
| Hub NIC effective routes | `10.90.0.0/16 -> VirtualNetworkGateway` still present | Routing. The route comes from the connection's configuration, not from whether the tunnel is up |
| Connection and gateway `provisioningState` | All Succeeded | The configuration is valid. Azure Resource Manager doesn't report the tunnel's health here |
| Shared keys compared by hash | Don't match | This is the cause |

Fix. One new random key on both connections. Connected again after 171 s; ping 3/3 and HTTP 200.

Lessons:
- Connection status lags. It still read Connected for about 3 minutes after the keys stopped matching. My hypothesis is that the existing tunnel stays up until it renegotiates; I didn't confirm that.
- "Succeeded" is about configuration, not traffic. Neither the connection resources nor the gateways showed anything wrong.
- Secrets can be compared without being shown. Comparing hashes in memory found the mismatch, and no key reached the screen or the evidence. In a real site-to-site VPN, the other side is a device someone else manages, and a key mismatch looks exactly like this.

## Finding: Azure accepted gateway transit on a Basic gateway

Microsoft's docs say gateway transit "can be used with all VPN Gateway SKUs except the Basic SKU", so I predicted a refusal. Instead, Azure accepted `allowGatewayTransit=true` on `peer-hub-to-spoke1` and `useRemoteGateways=true` on `peer-spoke1-to-hub` (exit 0). Both were reverted within seconds. The final state was false/false on every peering, and the P1 what-if matched its baseline.

Whether spoke traffic would actually have crossed the tunnel wasn't tested: there was no spoke VM. The lesson: an API accepting a setting doesn't make it supported. Check the documentation, and prove it with traffic. In production, the hub would use VpnGw1 or larger for transit.

## From the portal to code

`lab9/vpn.bicep` declares the branch VNet, NSG, public IP, `vgw-branch` and both connections. The `lab9/hub-gateway.bicep` module deploys `pip-vgw-hub` and `vgw-hub` into `rg-hubspoke-lab`.
- The shared key is a `@secure()` parameter supplied at deployment time. It's write-only, so what-if never shows it. The evidence log also filters any `sharedKey` line.
- A loop can't use a module output (`BCP178`). The hub gateway ID is built with `resourceId()`, with `dependsOn` on the module.
- What-if result ([lab9-04](../evidence/lab9-04-bicep-whatif.txt)): no creates or deletes. 7 resources show Modify, and every Modify line is noise of two kinds:
  - read-only state: `ipConfigurations.type`, `packetCaptureDiagnosticState`, `isMigratedLegacySKU`, `virtualNetworkGatewayMigrationStatus`;
  - stored defaults: `vpnStack: IPv4Only`, `authenticationType: PSK`, `ddosSettings`.

  The read-only properties can't be declared, so the diff can't be made fully clean.
- The `subnets.0 defaultOutboundAccess` line is not drift. Live, `snet-branch` is `false` and `GatewaySubnet` has no value. The line pairs the template's subnets with the live ones in a different order (the Lab 3 finding).

## Evidence

| File | Contents |
|---|---|
| `lab9-00-preflight.txt` | P1 state, address spaces, policy and exemptions, B1s quota, retail prices, budgets |
| `lab9-01-build.txt` | Branch network, public IPs, the policy refusal, exemptions, gateways, VMs, routes before the connection |
| `lab9-02-connection.txt` | Connection status, routes, traffic, byte counters, corrections (NSG tag check, counters vs. metrics) |
| `lab9-03-incidents.txt` | Gateway-transit test and revert; the shared-key incident from symptom to fix |
| `lab9-04-bicep-whatif.txt` | Lint, build, what-if of `lab9/vpn.bicep`, noise classification |
| `lab9-05-teardown.txt` | Teardown order and timings, verification, P1 what-if, budgets |

## Teardown and cost

Order:
1. The connections.
2. Both gateways, deleted in parallel: about 15 minutes.
3. `pip-vgw-hub`.
4. The branch exemption, then `rg-vpn-branch` (VMs, NICs, disks, VNet, NSG, branch public IP).
5. The hub exemption.

Afterwards: 0 gateways, connections, public IPs, exemptions and VMs. Both hub subnets have no IPs in use, and every peering is back to `allowGatewayTransit=False`, `useRemoteGateways=False`.

Cost estimate, not a billed figure:
- two Basic gateways for about 1.4 h: about $0.10;
- two public IPs: about $0.02;
- the connection meter ($0.015/h each, if billed for VNet-to-VNet): about $0.02;
- two B1s VMs: about $0.03.

Total about $0.20, against about $0.60 for the same session with VpnGw1 gateways.

## Limitations

- Basic SKU: no BGP, no active-active, no gateway transit, and a single instance. It isn't meant for production.
- The spokes can't reach the branch, and gateway transit was accepted but never tested with traffic.
- Same region, Azure on both ends. No site-to-site to a real device, no local network gateway, and no custom IPsec/IKE policy.
- The byte counters: only one connection resource counted traffic. I didn't find out why.
- The test VMs aren't in code. In production the shared key would live in Key Vault and be passed in at deployment.
