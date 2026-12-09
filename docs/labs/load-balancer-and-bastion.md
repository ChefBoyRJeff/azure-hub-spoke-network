# Lab 3: internal load balancer and Azure Bastion

[Back to the README](../../README.md)

11-05-2026 · Status: completed, verified, and torn down the same day · Resource group: `rg-hubspoke-lab`, on top of the Lab 1 network

## Why I did it

Two everyday tasks for an Azure administrator: put a pair of web servers behind a load balancer so one can fail without an outage, and give admins SSH access to private VMs without public IPs. The lab also tested how well the Lab 1 network holds up when a real workload lands on it. It turned up two NSG gaps, and both fixes went back into the Lab 1 code.

## Architecture

```mermaid
flowchart LR
  subgraph HUB["vnet-hub · 10.0.0.0/16"]
    CLIENT["vm-client · 10.0.1.10<br/>snet-shared (private, no NSG)"]
    BAS["bas-hub (Basic, 2 instances)<br/>AzureBastionSubnet · 10.0.3.0/26"]
  end
  subgraph S1["vnet-spoke1 · 10.1.0.0/16 · snet-workload 10.1.1.0/25"]
    FE["lb-spoke1-web (internal Standard)<br/>frontend 10.1.1.10 · TCP 443"]
    W1["vm-web1 · 10.1.1.4"]
    W2["vm-web2 · 10.1.1.5"]
    FE --> W1
    FE --> W2
  end
  ADMIN["Admin browser"] -->|"HTTPS 443"| BAS
  CLIENT -->|"TCP 443 over peering"| FE
  BAS -->|"SSH 22"| CLIENT
  BAS -->|"SSH 22 over peering<br/>Allow-SSH-From-Bastion (115)"| W1
  PROBE["Health probe 168.63.129.16"] -.->|"HTTP 443 every 5 s<br/>Allow-AzureLB-Probe-443 (3900)"| W1
  PROBE -.-> W2
```

| Design choice | Reason |
|---|---|
| Internal Standard Load Balancer, static frontend `10.1.1.10`, zones 1/2/3 | The web tier is reached only from inside the network, so there's no public IP. Standard is the supported SKU (Basic is retired) |
| Health probe HTTP on port 443, path `/`, every 5 s, threshold 1 | A probe that checks the app's answer, not only an open port, so a crashed web process is detected. The fast interval and threshold make failover measurable |
| Load-balancing rule TCP 443 -> 443, default distribution (5-tuple hash) | No session persistence needed for a stateless test page |
| Web server is plain HTTP on port 443 | Lab simplification, with no certificates to manage. A real web tier would serve TLS on 443 |
| VMs: Standard_D2als_v6, Ubuntu 24.04, no public IPs, static private IPs | B-series sizes are restricted on this subscription and Basv2 quota is 0. D2als_v6 passed both the SKU and the quota checks in preflight |
| Azure Bastion Basic in the hub | Browser-based SSH with no public IP on any VM. Basic has no native-client support, so connections go through the portal |
| Tests run through Run Command | Works through the VM agent and the platform address 168.63.129.16, so it needs no inbound access and no internet |

## Results

| Test | Result | Evidence |
|---|---|---|
| Direct to each backend, before the load balancer | Both answer | `lab3-00` |
| Probe health after the NSG fix | 0% -> 100% on both backends | `lab3-01` |
| Distribution, 50 new connections | 17/33, then 20/30 in the final run | `lab3-01`, `lab3-05` |
| Hairpin (backend to its own frontend) | 14 to vm-web2, 6 failed, 0 to itself, as documented (not supported) | `lab3-01` |
| Failover: stop the web service on vm-web2 under load | Traffic on vm-web1 only after ~7 s; vm-web2 back ~6 s after restart; 6 of 119 requests failed, all inside the window | `lab3-02` |
| Bastion -> vm-client (same VNet) | SSH key login, `sshd` log shows source 10.0.3.4 | `lab3-03` |
| Bastion -> vm-web1 (peered spoke) | SSH key login, source 10.0.3.5 (Bastion's second instance) | `lab3-03` |
| Code vs. live after the fixes | NSGs and route tables NoChange. Remaining lines are known peering noise | `lab3-04`, `lab3-06` |

## Incident 1: health probes at 0%

Symptom. After the load balancer was built, both backends showed 0% probe health and no request got through.

Diagnosis.
- The frontend was the first finding: the portal left the IP assignment at Dynamic (`10.1.1.6`) while the tests targeted `10.1.1.10`. I changed it to Static `10.1.1.10`, but probes were still at 0%.
- Network Watcher couldn't test the probe path. IP flow verify and next hop both refuse `168.63.129.16` (`IpAddressInRestrictedAddressSpace`).
- A packet capture on vm-web1 showed only 1 probe packet in 20 s, against 15 other packets from the same platform address. The web server was listening on `0.0.0.0:443`, so the packets were being dropped before they reached the VM.

Root cause. Lab 1's `Deny-VNet-Inbound` (priority 4000, source `VirtualNetwork`) also matches the probe source. The `VirtualNetwork` tag includes the platform's virtual IP `168.63.129.16`, and the deny is evaluated before the default `AllowAzureLoadBalancerInBound` at 65001.

Fix and proof. `Allow-AzureLB-Probe-443` at priority 3900, source `AzureLoadBalancer`, TCP 443. Probe packets went from 1 to 37 in 20 s, the VM started sending SYN-ACKs, and health went 0% -> 100% on both backends. The rule went into `modules/spoke.bicep` so both spokes get it.

Prevention. When you write your own `VirtualNetwork` deny rule above the defaults, add an explicit `AzureLoadBalancer` allow above it.

## Incident 2: Bastion took three attempts

| Attempt | Result | Cause |
|---|---|---|
| Before any attempt | Blocked by the subscription's *Block costly lab resources* policy | `bastionHosts` is on the deny list. A 1-day Waiver exemption scoped to `rg-hubspoke-lab` was created, then deleted at teardown |
| 1 | Validation error: zone `None` not supported for the public IP | The East US Bastion needs a zone-redundant public IP. Recreated `pip-bas-hub` with zones 1/2/3 |
| 2 | `BastionDeploymentUnavailable`: *"not currently available ... due to capacity restraints"* | Platform capacity in East US, not configuration. The failed host was deleted, and the subnet, exemption and public IP were kept |
| 3 | Succeeded, about an hour later | Same configuration |

Before attempt 3, IP flow verify predicted the next problem with no Bastion running: SSH from the Bastion subnet to the spoke VMs was Deny (`Deny-VNet-Inbound`). `Allow-SSH-From-Bastion` (priority 115) was added through code and verified as Allow before Bastion came up. Then the real logins worked. The hub VM needed no rule because `snet-shared` has no NSG, which is a gap in its own right (see limitations).

## Incident 3: a "total outage" that was my test

Symptom. After the code deploy, every request from vm-client failed: the frontend, both backends directly, and the internet.

Diagnosis. Routes, next hop, the NSG rule, the guest firewall and the activity log were all fine. curl showed TCP connecting in about 2 ms, then exit 35 (TLS error), from vm-client and also from the control VM in the spoke.

Root cause. The backends serve plain HTTP on port 443, as the HTTP probe shows. My new test used `https://`, so curl tried a TLS handshake with a server that doesn't speak TLS. Re-run with `http://`: 20/30 split, both backends answer, and the `https://` control fails with exit 35.

Lesson. A TCP connect followed by exit 35 means "wrong protocol", not "network down". Write the test from the listener and probe configuration.

## From the portal to code

- NSG fixes: rules 115 and 3900 are in `modules/spoke.bicep` and were deployed through code.
- Load balancer: `lab3/lb.bicep` describes the portal-built load balancer and backend NICs, checked with what-if only and not deployed. Declaring `numberOfProbes: 1` and `disableOutboundSnat: true` (portal-set values) removed their drift lines. The remaining differences are read-only noise, a zone-order difference, and the missing tags: the portal-built load balancer was untagged.
- Explicit private subnet: `snet-shared` reads `defaultOutboundAccess=false` live. That's now declared in `main.bicep`, so the intent doesn't depend on an API-version default.
- Bastion subnet: declared during the lab, then removed from code and from Azure at teardown. The `hubBastionSubnetPrefix` range is kept so rule 115 is ready for a rebuild.

## What-if finding: subnets are listed by name

What-if showed `subnets[0] + defaultOutboundAccess: false`. I first read index 0 as `snet-shared`, the first subnet in the template. The line stayed after `snet-shared` was declared `false` and read `False` live, so it was `AzureBastionSubnet`. What-if lists the subnets sorted by name (`AzureBastionSubnet`, `GatewaySubnet`, `snet-shared`), just as it does NSG rules. My earlier "correction" that the deploy had made `snet-shared` private is retracted in the evidence (`lab3-04`, `lab3-05`).

## My process mistakes

| What happened | Caught by | Change |
|---|---|---|
| A deploy ran from the first-round files, because the guard only checked for planned deletions | Comparing the file on disk afterwards | Every block now checks each expected line and stops before touching Azure if any check is False |
| A file was copied while it was still being edited, so the copy lacked one line | That new guard (one check came back False) | Copy only after the edit finishes, then verify the size on disk |
| An open VS Code tab saved an older version over a fix | What-if still showing the old drift | Write to side files, close the tab, then `Move-Item` |
| `az network bastion delete` hung at a hidden y/n prompt | The script stopped responding. Bastion was deleted in the portal | Never send stderr to `$null` on a command that can prompt |
| Failover run 1 measured nothing | Empty timings | Run Command uses `/bin/sh`, so bash-only `$SECONDS` is empty. Use `date +%s` |

## No internet access, on purpose

Neither the hub client nor the web VMs could reach the internet (curl timeout). That's expected for two reasons. `snet-shared` is a private subnet with no NAT gateway or public IP. The spoke route table sends `0.0.0.0/0` to `10.0.1.4`, where no appliance is deployed. Platform access still works: the wireserver returned 200, and Run Command keeps working.

## Evidence

| File | Contents |
|---|---|
| `lab3-00-preflight-and-build.txt` | Network state, SKU and quota check, free IPs, NICs, VMs, web server, direct tests |
| `lab3-01-internal-lb.txt` | Load balancer config, the Dynamic-frontend finding, the probe incident (capture, fix, 0->100%), hairpin, distribution re-test |
| `lab3-02-failover.txt` | Failover: invalid run 1 (sh vs bash) and the measured run 2 |
| `lab3-03-bastion.txt` | Policy and exemption, subnet, keys, attempt 2 capacity failure, IP flow verify prediction, attempt 3 success, `sshd` login proof |
| `lab3-04-bicep-whatif.txt` | What-if passes 1–3, the code deploy, the guard catch, the correction and its retraction |
| `lab3-05-client-connectivity-incident.txt` | The https-vs-http test artifact: Azure-side checks, in-VM checks, control VM, re-test |
| `lab3-06-teardown.txt` | Teardown, the hung delete, remaining resources, what-if after teardown, budgets |

## Teardown and cost

Removed: Bastion, three VMs with their NICs and OS disks, the load balancer, `pip-bas-hub`, `AzureBastionSubnet`, the policy exemption, and the local lab SSH key pair. The Lab 1 network stays (7 resources, $0). After teardown: 0 running VMs in the subscription, hub subnets `snet-shared` and `GatewaySubnet`, and what-if with no subnet or delete lines.

All resources ran for roughly 3 hours: three D2als_v6 VMs, about 1 hour of Bastion Basic, a Standard public IP and the load balancer. The subscription budget `budget-az104-lab` showed $0.76 of $10 for the period after teardown. That figure covers the whole period, not only this lab, and usage can take hours to appear, so the lab's own cost isn't isolated here.

## Limitations

- The load balancer was built in the portal and `lab3/lb.bicep` was what-if checked, not deployed. A rebuild from code would need the VMs created first, and hasn't been tested.
- Plain HTTP on port 443, not TLS.
- One test client. The 5-tuple hash spread depends on source ports. The six consecutive failures during failover were recorded, not explained.
- `snet-shared` has no NSG. Bastion reached vm-client without any rule. That's a Lab 1 gap, and next on the list.
- Bastion Basic is portal-only. Native client and IP-based connections need Standard.
