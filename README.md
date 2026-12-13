# Azure Hub-and-Spoke Network

A hub-and-spoke network in Azure, built with Bicep while I studied for AZ-104, and then used as the base for four more labs: bringing a portal-built network under code, a load balancer with Bastion, Azure DNS and a VNet-to-VNet VPN. Each of those labs ended with traffic tests, at least one real problem I had to work out, and a teardown. Everything ran in my own pay-as-you-go subscription, so it's lab work, not production.

> **Status:** the Lab 1 network is still deployed in `rg-hubspoke-lab` and costs $0. On 12-09-2026 every Bicep file built with no warnings and what-if matched the live network with only known noise ([check](docs/evidence/check-2026-12-09.txt)). Labs 2, 3, 5 and 9 were torn down after they ran; their code and evidence are here.

| VNet | Address space | Subnet | Prefix | Usable IPs |
|---|---|---|---|---|
| vnet-hub | 10.0.0.0/16 | snet-shared | 10.0.1.0/26 | 59 |
| vnet-hub | 10.0.0.0/16 | GatewaySubnet | 10.0.2.0/27 | 27 |
| vnet-spoke1 | 10.1.0.0/16 | snet-workload | 10.1.1.0/25 | 123 |
| vnet-spoke2 | 10.2.0.0/16 | snet-workload | 10.2.1.0/25 | 123 |

Azure keeps 5 addresses in every subnet, which is why a /26 has 59 usable addresses and not 64. None of the ranges overlap, because peered VNets can't. Lab 2 used 10.20.0.0/16 and up, and Lab 9's branch used 10.90.0.0/16, so they never collided with these.

## Architecture
```mermaid
flowchart LR
  subgraph S1["vnet-spoke1 · 10.1.0.0/16"]
    W1["snet-workload · 10.1.1.0/25<br/>NSG + route table"]
  end
  subgraph HUB["vnet-hub · 10.0.0.0/16"]
    SHARED["snet-shared · 10.0.1.0/26<br/>future NVA at 10.0.1.4"]
    GW["GatewaySubnet · 10.0.2.0/27<br/>used in Lab 9"]
  end
  subgraph S2["vnet-spoke2 · 10.2.0.0/16"]
    W2["snet-workload · 10.2.1.0/25<br/>NSG + route table"]
  end
  S1 <-->|VNet peering| HUB
  HUB <-->|VNet peering| S2
  S1 -.-|"no direct peering (not transitive)"| S2
```

## The network (Lab 1)
Both spokes are one entry each in an array in `main.bicep`, and a loop calls `modules/spoke.bicep` for each one: VNet, subnet, NSG, route table and the spoke-to-hub peering. The module returns the VNet ID, and `main.bicep` uses it for the hub-to-spoke peering. Adding a third spoke is one more entry in the array. Both loops run with `@batchSize(1)`, because Azure can't change two peerings on the same VNet at once.

The NSGs were the part that taught me the most. Azure's default `AllowVnetInBound` rule allows everything in the `VirtualNetwork` service tag, and that tag includes peered VNets, so by default a spoke trusts everything in the hub. Each spoke NSG ends with my own deny at 4000 and allows only what's needed above it:

| Priority | Rule | Allows |
|---|---|---|
| 100 | Allow-HTTPS-From-Hub | TCP 443 from the hub |
| 110 | Allow-Mgmt-From-Shared | TCP 22 and 3389 from the hub's shared subnet |
| 115 | Allow-SSH-From-Bastion | TCP 22 from the Bastion range (added in Lab 3) |
| 120 | Allow-Intra-Subnet | Anything inside the workload subnet (added 10-21-2026) |
| 3900 | Allow-AzureLB-Probe-443 | Load balancer health probes (added in Lab 3) |
| 4000 | Deny-VNet-Inbound | Denies all other `VirtualNetwork` traffic |

Without rule 120, my deny would also block VMs in the same subnet, because `VirtualNetwork` includes the subnet itself. Every resource carries the tags `project`, `environment`, `owner` and `costCenter`.

Each spoke's route table sends `0.0.0.0/0` to 10.0.1.4 in the hub, where a firewall or network virtual appliance would inspect traffic. I didn't deploy one, to stay at $0, so the route shows the design rather than a working path. That had a side effect I found later in my [monitoring project](https://github.com/ChefBoyRJeff/azure-monitoring-incident-response): with nothing at 10.0.1.4, the route blackholes everything leaving the spoke for a public address, including Azure Storage, and a Network Watcher packet capture couldn't upload. I added a `Microsoft.Storage` service endpoint to each spoke subnet. Its routes are more specific than `0.0.0.0/0`, so storage traffic goes around the blackhole, and the capture uploaded. The trade-off is that storage traffic would skip a future hub firewall.

Deploy, check and teardown steps: [docs/runbooks/deploy-and-teardown.md](docs/runbooks/deploy-and-teardown.md).

## Bringing a portal build under code (Lab 2)
Most real environments weren't built from code, so I built a small hub and spoke with two VMs by hand in the portal, then exported and decompiled it. The decompile gave 18 errors, because the export declared subnets and peerings twice. I cleaned it up until what-if showed 0 creates and 0 deletes against the live environment, then found four problems in my own portal build: the same NSG on the subnet and the NIC, peering names swapped between the two sides, no tags, and NSGs with only default rules, which let all traffic in from the peered VNet.

I fixed each one through code, one at a time, and proved it with a test matrix that includes traffic that should be blocked: 8 of 8 passed, including TCP 8080 timing out where it used to work. A blocked test only passes on a timeout, because "connection refused" means the packet got through and nothing was listening. Renaming the peerings also gave me a controlled failure: what-if showed two clean creates and the deployment still failed with `AnotherPeeringAlreadyReferencesRemoteVnet`. What-if predicts property changes; it doesn't check every service rule.

Details: [docs/labs/portal-to-code.md](docs/labs/portal-to-code.md).

## Load balancer and Bastion (Lab 3)
Two web VMs in spoke1 behind an internal Standard Load Balancer, and SSH through Azure Bastion with no public IP on any VM. Both health probes came up at 0%. Network Watcher can't test the probe address (168.63.129.16), so I ran a packet capture on a backend: 1 probe packet in 20 seconds. The cause was my own Lab 1 rule. The `VirtualNetwork` tag includes 168.63.129.16, so my deny at 4000 blocked the probes before Azure's default load balancer allow at 65001. An `AzureLoadBalancer` allow at 3900 brought it to 37 packets in 20 seconds and 100% health.

Failover measured by stopping the web service on one VM under load: traffic moved in about 7 seconds, came back about 6 seconds after the restart, and 6 of 119 requests failed in that window. Bastion took three attempts (a zone-redundant public IP, then a capacity error in East US), and IP flow verify predicted the SSH block into the spoke before Bastion was even up. Both NSG fixes went back into the Lab 1 module.

Details: [docs/labs/load-balancer-and-bastion.md](docs/labs/load-balancer-and-bastion.md).

## DNS (Lab 5)
Azure's built-in DNS only resolves VM names inside the same VNet, and peering doesn't share names. A private zone, `hubspoke.internal`, linked to the hub with auto-registration and to spoke1 for resolution only, fixed that. The auto-registered record disappeared within 30 seconds of deallocating its VM.

For the incident I deleted spoke1's link and diagnosed it like a ticket. The answer was in the NXDOMAIN's authority section: from the spoke, the public DNS root answered, so the private zone was invisible; from the hub, the private zone answered "no such name". Same error code, two different meanings. During the outage one name kept working from the VM's cache (TTL 300) while another failed at once (TTL 10). I also built a public zone without buying a domain: Azure's name servers answered for it, and 8.8.8.8 said it didn't exist.

Details: [docs/labs/dns.md](docs/labs/dns.md).

## VPN between two networks (Lab 9)
Basic VPN gateways in the hub's `GatewaySubnet` and in a separate VNet standing in for a branch office, joined by a VNet-to-VNet IPsec connection. Basic was about $0.04 an hour against $0.19 for VpnGw1, at the cost of no BGP and no gateway transit. My policy blocked the gateways at first, as it should; with a 24-hour exemption they deployed in under 34 minutes and connected in about 6. Ping and HTTP worked both ways.

For the incident I changed the shared key on one side. Both connections still said Connected for about 3 minutes, the route stayed, and everything said Succeeded. Only comparing the two keys, by hash so neither was ever displayed, showed the cause. A new key on both sides reconnected in 171 seconds. I also found that Azure accepted gateway transit on a Basic gateway, which Microsoft's docs say isn't supported; I reverted it and wrote it down. The whole lab ran for about an hour and a half and cost about $0.20.

Details: [docs/labs/vpn.md](docs/labs/vpn.md).

## Application security groups (AZ-104 gap session)
A separate test VNet with a web VM in `asg-web` and a client VM in `asg-clients`, and NSG rules written against the groups instead of addresses. Taking the client out of its group, with no IP or rule change, closed port 8080 (curl timed out), and putting it back opened it again. Two things I hadn't expected: effective security rules show an ASG as its resource ID, not the IPs behind it, and an allow rule whose source ASG is empty drops out of the effective rules entirely.

Details: [docs/labs/application-security-groups.md](docs/labs/application-security-groups.md).

## Cost
A budget and a policy that blocks expensive resource types were in place before the first deployment, and the policy was tested. Lab 1 is free while idle. The labs with VMs or gateways were built, tested and torn down in one sitting, with VMs deallocated between tests. Estimates per lab are on each lab page; the subscription's budget showed $0.76 of $10 after Lab 3 and $3.05 after Lab 9 for the month so far.

## Repository layout
| Path | Contents |
|---|---|
| `main.bicep` | Lab 1: hub VNet, the spoke list, hub-to-spoke peerings |
| `modules/spoke.bicep` | Lab 1: one spoke (VNet, NSG, route table, spoke-to-hub peering) |
| `modules/vm.bicep`, `vms.bicep` | A VM layer for Lab 1 (three B1s VMs, including an NVA at 10.0.1.4). What-if reviewed, never deployed |
| `lab2/` | The portal build as Bicep, with the findings fixed, and `Test-Lab2Connectivity.ps1` (the test matrix) |
| `lab3/lb.bicep` | The portal-built load balancer as code (what-if only) |
| `lab5/dns.bicep` | Private and public zones, links and records (what-if: 9 of 9 NoChange) |
| `lab9/` | Branch VNet, gateways and connections (`vpn.bicep`, `hub-gateway.bicep`) |
| `az104-gaps/core.bicep` | AZ-104 gap session: the ASG test network plus the VMs and storage the other repos' gap pages used (deployed 12-11-2026, torn down 12-12-2026) |
| `docs/labs/` | One page per lab: design, results, incidents, evidence, teardown, limitations |
| `docs/runbooks/` | Deploying, checking and tearing down the network |
| `docs/evidence/` | Unedited command output from every lab, with IDs masked |
| `docs/interview-guide.md` | How I walk through this project, and the questions I expect |

Compiled ARM JSON and raw portal exports are gitignored. Subscription and tenant IDs in the evidence are replaced with `<guid>`.

## Limitations
- No firewall or appliance in the hub, so the spoke routes show the design but were never traffic-tested. A route break-and-fix exercise is the one scenario from my original plan I haven't done.
- The hub's `snet-shared` has no NSG. Lab 3 showed Bastion could reach the hub VM without any rule.
- `vms.bicep` and the Lab 3 load balancer code were what-if checked, never deployed. A fresh rebuild of Lab 2 from its Bicep hasn't been tested since the teardown.
- Lab 9 used the cheapest gateway, in one region, with Azure on both ends: no BGP, no real on-premises device, and gateway transit was accepted but never tested with traffic.
- Some things are still hypotheses, and the lab pages say which: why the VPN status lagged, how an authoritative server answers a CNAME query, and where the security admin rule in Lab 2 came from.

All names and addresses here are from my own lab subscription; IDs are masked and the public DNS zone used a documentation address (203.0.113.10).
