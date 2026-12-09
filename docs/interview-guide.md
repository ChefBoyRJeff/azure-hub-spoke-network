# Interview guide

How I talk about this project in an interview. Everything happened in my own pay-as-you-go subscription while I studied for AZ-104, so I describe it as hands-on lab work, not production experience. Every number below comes from a test I actually ran; the evidence files are in [`evidence/`](evidence/) and each lab page links its own.

## The 30-second version
I built a hub-and-spoke network in Bicep: a hub and two spokes from one reusable module, with NSGs that don't trust the peered networks and routes that send spoke traffic to the hub. Then I used it for four more labs. I took a network I'd built by hand in the portal, brought it under code, found four problems in it and proved the fixes with traffic. I put two web servers behind an internal load balancer with Bastion for access, set up private and public DNS, and connected the hub to a second network over a VPN. Each lab had a real problem in it: health probes blocked by my own NSG rule, a DNS link that went missing, a VPN shared key that didn't match. I tore everything down after each lab and kept the evidence.

## 3-5 minute walkthrough
Problem (30 s). A single flat network gets hard to secure as an organization grows. Hub-and-spoke puts shared services in one hub and isolates workloads in spokes that only connect to the hub. The second problem is one every team has: environments built by hand in the portal drift from standards and can't be rebuilt.

Lab 1, built from code (60 s).
- A hub VNet and two spokes, deployed from Bicep. Each spoke comes from one reusable module, driven by an array, so adding a spoke is one line.
- Peerings in both directions. The loops run one at a time with `@batchSize(1)`, because Azure can't update two peerings on the same VNet at once.
- Least-privilege NSGs that override Azure's default `AllowVnetInBound` rule, and route tables that send spoke egress to a future network virtual appliance in the hub.
- Cost guardrails first: a budget, and an Azure Policy that blocks expensive resource types, tested by trying to create a NAT gateway and getting `RequestDisallowedByPolicy`.

Lab 2, portal to code (2 min).
- I built a small hub and spoke with two VMs by hand in the portal, then exported and decompiled it. The decompile produced 18 errors, because the export declared subnets and peerings twice. I cleaned it up until what-if showed 0 creates and 0 deletes against the live environment.
- Then I found four problems in the portal build: the same NSG on both the subnet and the NIC, peering names swapped between the two sides, no tags, and NSGs with only default rules, which let all traffic in from the peered VNet.
- I fixed each one through code, one at a time: capture before-evidence, edit, what-if, compare with the previous what-if, deploy, verify.
- I proved the result with a test matrix that includes traffic that should be blocked. 8 of 8 passed, including TCP 8080 timing out where it used to succeed.

Labs 3, 5 and 9 (1 min).
- Load balancer: both health probes at 0% because my own `VirtualNetwork` deny also matched the probe address. A packet capture proved it; one rule fixed it; failover measured at about 7 seconds.
- DNS: deleted a private zone link on purpose and found it from the NXDOMAIN authority section, not the portal.
- VPN: a shared-key mismatch that still showed Connected for 3 minutes, found by comparing key hashes.

Close (15 s): "What I'd highlight: what-if isn't validation. My peering rename looked clean in what-if and still failed at deployment, and I had to prove security fixes with traffic, not just configuration."

## 10-minute deep dive (pick by audience)
| Minutes | Topic | Show |
|---|---|---|
| 0-2 | Lab 1 design: address plan, spoke module, peering, NSG rule order, routes and the storage blackhole | README, `modules/spoke.bicep` |
| 2-4 | Portal to code: export, the 18 decompile errors and why, the what-if baseline, the four findings | [portal-to-code](labs/portal-to-code.md), `lab2-01`, `lab2-02` |
| 4-5 | Controlled failure: the peering rename and `AnotherPeeringAlreadyReferencesRemoteVnet` | `lab2-11` to `lab2-15` |
| 5-7 | Load balancer: probes at 0%, the packet capture, the 3900 rule, failover timing | [load balancer](labs/load-balancer-and-bastion.md), `lab3-01`, `lab3-02` |
| 7-8 | DNS: reading the NXDOMAIN authority section, caches and TTLs | [DNS](labs/dns.md), `lab5-03` |
| 8-10 | VPN: the shared-key incident, "Succeeded" vs. connected, gateway transit on Basic | [VPN](labs/vpn.md), `lab9-03` |

## Problems worth telling (situation, action, result)
| Story | What happened | What I did | Result |
|---|---|---|---|
| A clean what-if that still failed | Renaming two peerings showed two clean creates in what-if, no warning | Deployed anyway, on purpose, to see what Azure does. It failed with `AnotherPeeringAlreadyReferencesRemoteVnet`; the old peerings stayed Connected. Deleted the hub side (the spoke side showed `Disconnected` at once), then the spoke side, then redeployed | Correct names, drift check clean. What-if predicts property changes, not service rules ([lab2-11](evidence/lab2-11-whatif-b3-predelete.txt) to [lab2-15](evidence/lab2-15-verify-b3.txt)) |
| NSGs that trusted everything | The portal build's NSGs had only default rules, so TCP 8080 from the hub reached the spoke | Least-privilege rules ending in my own `VirtualNetwork` deny, and a test matrix with an expected result for every test, including blocked ones | 8 of 8 passed, TCP 8080 timed out ([lab2-21](evidence/lab2-21-connectivity-matrix-b5.txt)) |
| A test that left a VM running | Ctrl+C during `az vm start` interrupted the cleanup in my script's `finally` block | A power-state check caught it; deallocated by hand | Now I check power state after every interrupted run. `finally` makes cleanup the default, not a guarantee |
| Health probes at 0% | Both backends unhealthy; Network Watcher refuses the probe address | Packet capture on a backend: 1 probe packet in 20 s with the web server listening. My `VirtualNetwork` deny matched the probe source 168.63.129.16 | `AzureLoadBalancer` allow at 3900: 37 packets in 20 s, 100% health, fix back in the Lab 1 module ([lab3-01](evidence/lab3-01-internal-lb.txt)) |
| A "total outage" that was my test | Every request from the client failed after a deploy | Checked routes, next hop, NSG, guest firewall, activity log, and a control VM. curl connected in 2 ms, then TLS error 35 | My test used `https://` against a plain HTTP server. Write the test from the listener and probe config ([lab3-05](evidence/lab3-05-client-connectivity-incident.txt)) |
| A missing DNS link | The spoke couldn't resolve hub names | Three hypotheses; the NXDOMAIN authority section showed the public root answering from the spoke and the private zone answering from the hub | Re-created the link; everything recovered at once ([lab5-03](evidence/lab5-03-incident-link-removed.txt)) |
| A VPN that said Connected | After a key change, status stayed Connected for ~3 min, routes stayed, everything Succeeded | Compared the two shared keys by SHA-256 hash in memory | Mismatch confirmed; new key on both sides reconnected in 171 s ([lab9-03](evidence/lab9-03-incidents.txt)) |
| Azure accepted an unsupported setting | Gateway transit on a Basic gateway, which the docs say isn't supported, returned exit 0 | Reverted within seconds and recorded it | An accepted setting isn't a supported one ([lab9-03](evidence/lab9-03-incidents.txt)) |

## Questions I expect

### The network and the portal build
**Q: Why hub-and-spoke instead of one big VNet?**
Isolation and central control. Each workload gets its own spoke, so a problem or a misconfiguration in one doesn't reach the others, and shared services such as a firewall, VPN gateway, or DNS are deployed and paid for once in the hub. The cost is more peerings and routing to manage.

**Q: Can spoke1 talk to spoke2?**
Not by default. Peering isn't transitive: both spokes peer with the hub, but not with each other. To connect them, you either peer them directly or route through an appliance in the hub. My route tables send spoke traffic to 10.0.1.4 in the hub for that reason. The appliance itself isn't deployed, to keep the lab at $0.

**Q: Why did you need a deny rule when NSGs already have one?**
Because the default `AllowVnetInBound` rule at priority 65000 allows anything in the `VirtualNetwork` service tag, and that tag includes peered VNets. The default deny at 65500 never gets reached for that traffic. So I added my own `Deny-VNet-Inbound` at priority 4000 and allowed only what each workload needs above it. In Lab 2, the portal-built NSGs had only the defaults, which is why TCP 8080 from the hub got through.

**Q: What was wrong with the exported template?**
The export declared subnets and peerings twice: inline inside each VNet and again as separate child resources. The two copies referenced each other, which caused circular-dependency and self-reference errors, and everything pointing at them failed too: 18 errors. I kept subnets inline, kept peerings as child resources, and built the NIC subnet IDs from the VNet. Then I didn't trust it until what-if showed zero creates and zero deletes against the real environment.

**Q: Walk me through the peering rename failure.**
You can't rename an Azure resource, so renaming means delete and recreate. Bicep in incremental mode never deletes, so changing the names in code tries to add two new peerings next to the old ones. What-if showed two clean creates and no warning. I deployed anyway, on purpose, and it failed with `AnotherPeeringAlreadyReferencesRemoteVnet`, because a VNet can't have two peerings to the same remote VNet. The old peerings were still connected afterward, so nothing broke. When I deleted the hub side first, the spoke side immediately showed `Disconnected`. Then I deleted the spoke side and redeployed with the correct names. Lesson: what-if predicts property changes; it doesn't check service rules.

**Q: How did you prove the NSG changes worked?**
With traffic, including negative tests. My script runs ping and TCP tests through Run Command, so there are no public IPs, and Network Watcher IP flow verify names the exact rule that allows or denies each flow. Every test has an expected result. A blocked test passes only on a timeout: an NSG silently drops the packet, while "connection refused" means the packet reached the VM and nothing was listening. Counting both as blocked would hide a broken rule.

**Q: What does the route table tell you?**
Two things I saw in the effective routes. Longest prefix match: the platform installs a `10.0.0.0/8` drop route, but the more specific `/16` peering route wins, so the traffic flows. And a route isn't a path: `0.0.0.0/0 -> Internet` is listed, but with default outbound access off and no public IP or NAT gateway, the VMs still have no internet access.

**Q: Did anything surprise you?**
The raw effective-rules JSON showed a second security layer I didn't create: an Azure Virtual Network Manager security admin rule. Admin rules are evaluated before NSGs and can't be overridden by them. It only blocked some outbound IPv6, so it didn't affect my tests, but it's a real place to look when an NSG looks right and traffic is still blocked.

**Q: What went wrong operationally?**
An interrupted test run left a VM running. My script deallocates both VMs in a `finally` block, but I pressed Ctrl+C while `az vm start` was in flight. The start had already reached Azure, and the cleanup itself got interrupted. A power-state check caught it, and I deallocated by hand. Lesson: a safety mechanism should be verified, and it shouldn't be the only one. Auto-shutdown would be the second guard.

**Q: How do you keep this cheap?**
Guardrails before deploying: a budget with alerts, and a Deny policy for expensive resource types, which I tested. VNets, NSGs, route tables, and idle peering are free. The VMs stayed deallocated except during tests, so the only charge was two OS disks, about $5 a month, until I tore Lab 2 down.

**Q: What would you change for production?**
Deploy a real inspection point in the hub (Azure Firewall or an NVA) so the routes actually go somewhere. Enforce tags with Azure Policy. Run what-if on pull requests in a pipeline, which I built in my CI/CD project. Use a parameter file per environment. Add NSG flow logs. And use a deployment stack or complete mode so deletions are part of the reviewed change, not a manual step.

### Load balancer and Bastion
Two-minute version: "I put two web VMs in a spoke behind an internal Standard Load Balancer and gave admins SSH through Azure Bastion, with no public IPs on any VM. The load balancer came up with both health probes at 0%. Network Watcher can't test the probe address, so I ran a packet capture on the VM: only one probe packet arrived in 20 seconds. The cause was my own Lab 1 rule. My `VirtualNetwork` deny at priority 4000 also matches the probe source, 168.63.129.16, and it's evaluated before Azure's default load balancer allow at 65001. One allow rule for the `AzureLoadBalancer` tag at 3900 fixed it: 37 probe packets in 20 seconds, and 100% health. Then I measured failover by stopping the web service on one VM under load: traffic moved in about 7 seconds, it came back about 6 seconds after the restart, and 6 of 119 requests failed in that window. For Bastion, IP flow verify predicted the SSH block into the spoke before Bastion was even up. I added the rule through code, verified it, and the logins worked. The VM logs show the source as the Bastion subnet. Both NSG fixes went back into the Lab 1 Bicep module."

**Q: Why did your health probes fail when Azure has a default rule allowing the load balancer?**
Default rules are at 65000 and above, and my custom deny was at 4000. The `VirtualNetwork` service tag includes the host virtual IP `168.63.129.16`, which is where probes come from, so my deny matched first. The fix is an explicit `AzureLoadBalancer` allow above the deny. I proved the cause by experiment: probe packets went from 1 to 37 per 20 seconds after the rule, with nothing else changed.

**Q: How did you troubleshoot without Network Watcher?**
IP flow verify and next hop both refuse the platform address with `IpAddressInRestrictedAddressSpace`. So I went one layer down: confirmed the web server listened on `0.0.0.0:443`, then captured packets on the backend. A listening service plus missing probe packets put the drop outside the VM, which pointed at the NSG.

**Q: The first test sent 20 out of 20 connections to one VM. Is the load balancer broken?**
No. Azure Load Balancer distributes by a hash of the 5-tuple, not round-robin, and that run started right after one backend turned healthy. A 50-connection re-test gave 17/33, and the final run 20/30. I recorded the 20/0 result rather than hiding it, and re-tested with a bigger sample.

**Q: Why did requests from a backend to its own load balancer fail?**
Hairpinning isn't supported on Azure Load Balancer. When a backend's flow hashes back to itself, it fails. I saw 6 failures and 14 successes to the other VM, and 0 to itself.

**Q: What does your failover number depend on?**
Mainly the probe settings: a 5-second interval and a threshold of 1, so the backend is marked down at the first failed probe. Also on when the crash falls inside the probe interval. The failures came only in the window between the crash and the next probe.

**Q: Why Bastion instead of a jump box with a public IP?**
No public IP on any VM, no inbound SSH from the internet, and access goes through Entra sign-in to the portal. The trade-offs are cost, about $0.19 an hour for Basic, and that Basic is portal-only. Also, my subscription's cost policy blocked Bastion, so I used a one-day exemption scoped to the lab resource group and deleted it at teardown.

**Q: Bastion failed twice. What happened?**
The first failure was configuration: in East US, Bastion needed a zone-redundant public IP, and I'd created one with no zone. The second was `BastionDeploymentUnavailable`, a capacity limit in the region, which no configuration change fixes. I checked every prerequisite to rule out my side, kept the subnet and IP, and retried later. It succeeded with the same configuration.

**Q: Tell me about a mistake you made.**
Two from this lab. First, a deploy ran from the wrong version of a file, because my safety check only looked for deletions. Now every run checks each expected line and stops before touching Azure if one is missing. That check caught the next mistake, a file copied before an edit finished. Second, I misread a what-if index and "corrected" my own evidence wrongly. What-if lists subnets by name, not template order. I found it when the line stayed after the fix, and I recorded the retraction rather than deleting the earlier note.

**Q: Everything failed from the client after a deploy. How did you approach it?**
I didn't assume the deploy broke it. I checked the Azure side (subnet, NIC, effective routes, next hop, the NSG rule, and the activity log for any change), then inside the VM, plus a control test from another VM. curl connected over TCP in 2 ms, then failed with a TLS error, from both VMs. That ruled out the network. My test used `https://` against a plain HTTP server.

### DNS
Two-minute version:

"Azure's built-in DNS only resolves VM names inside the same VNet, and peering doesn't share names. So I created a private zone and linked it to the hub with auto-registration and to a spoke for resolution only.
- The hub VM appeared in the zone by itself.
- The spoke VM needed a manual record.
- I added a CNAME for a friendly service name.

Then I deleted the spoke's link and diagnosed it like a ticket. The key was the authority section of the NXDOMAIN answer. From the spoke, the public DNS root answered, so the private zone was invisible. From the hub, the private zone answered 'no such name'. Same error code, two different meanings. Records and the VNet's DNS settings were fine, and the link list confirmed it. Re-adding the link fixed it immediately.

One thing caught my eye: during the outage, one name still worked from the VM's cache for up to five minutes, while another failed at once, because of their TTLs. I also built a public zone without buying a domain. Azure's name servers answered for it, but 8.8.8.8 didn't know it existed, which is exactly what delegation fixes."

**Q: Why can't VMs in peered VNets resolve each other by name?**
Azure-provided DNS scopes VM names to the VNet. Peering gives IP connectivity, not name sharing. You need a private DNS zone linked to every VNet that should resolve the names, or your own DNS servers.

**Q: Registration link vs. resolution link?**
A registration link creates and deletes A records for VMs in that VNet automatically. A VNet can have one registration link across all private zones, but many resolution links. A resolution link only lets VMs query the zone. I measured the lifecycle: the auto-registered record disappeared within 30 seconds of deallocating the VM.

**Q: A user says a name returns NXDOMAIN. How do you tell a missing record from a missing link?**
Look at the authority section. With `dig`, an SOA of `azureprivatedns.net` means the private zone answered and the record doesn't exist. An SOA from the public root means the zone isn't visible from that VNet: a missing link, or the VNet using different DNS servers. Then check the record sets, the VNet's DNS settings and the zone's links, in that order.

**Q: Why did some names keep working during your outage?**
The VM's local resolver cached answers for their TTL. The CNAME had a 300-second TTL, so it kept resolving from the cache. The auto-registered record had a 10-second TTL and failed almost at once. To bypass the cache, query 168.63.129.16 directly.

**Q: What does delegation do for a public zone?**
The domain's registry gets NS records pointing at the zone's Azure name servers. Without delegation, the zone answers only if you ask its name servers directly. Recursive resolvers like 8.8.8.8 never find it. I showed both.

**Q: Why four name servers in different TLDs?**
So that a problem with one top-level domain's infrastructure can't make the zone unreachable.

**Q: How did you manage it as code?**
I built in the portal, then wrote Bicep for both zones, the links and the manual records. What-if showed 9 of 9 NoChange on the first pass. I deliberately left the auto-registered record and the SOA and NS records out, because Azure manages them.

### VPN
Two-minute version:

"The hub had a `GatewaySubnet` reserved since Lab 1, so I used it for a VPN. I put a Basic VPN gateway in the hub and another in a separate VNet standing in for a branch site, then connected them with a VNet-to-VNet IPsec connection. I chose Basic on cost: about 4 cents an hour against 19 for VpnGw1. That meant no BGP and no gateway transit.

- Guardrail first. My policy blocks VPN gateways, so creating one failed with `RequestDisallowedByPolicy`. I added a 24-hour exemption scoped to one resource group, and the gateways deployed in under 34 minutes.
- Proof. After the connection showed Connected, the hub VM's effective routes had the branch range with the gateway as next hop, and ping and HTTP worked both ways. Inside the VM the route just pointed at the subnet gateway, because Azure does the VPN routing.
- Incident. I changed the shared key on one side. The status still said Connected for about three minutes, then both sides dropped. The route was still there and everything said Succeeded. Only comparing the keys, by hash so I never displayed them, showed the cause. A new key on both sides reconnected in under three minutes.
- Surprise. I expected Azure to refuse gateway transit on a Basic gateway, because the docs say it isn't supported. It accepted the setting. I reverted it and wrote down that an accepted setting isn't a supported one.

Then I wrote the whole setup in Bicep. What-if showed no real drift, and I tore everything down the same evening, for about 20 cents."

**Q: VNet peering or a VNet-to-VNet VPN?**
Peering uses Microsoft's backbone with no gateway: lower latency, more bandwidth, no hourly cost, but it isn't transitive. A VPN sends traffic through gateways over an encrypted IPsec tunnel. It's limited by the gateway SKU (Basic is about 100 Mbps), and the gateways bill by the hour. You'd choose a VPN when the tunnel must be encrypted, or when one gateway already serves on-premises connections. For plain VNet-to-VNet traffic in Azure, peering is usually the better choice.

**Q: What's special about the GatewaySubnet?**
The name is fixed. A /27 or larger is recommended, and Microsoft says not to put an NSG on it. The gateway's instances take IP addresses from it: my routes showed `10.0.2.5` as the hub gateway's next hop.

**Q: The connection says Connected but traffic fails. Where do you look?**
- Effective routes on the source NIC: is the remote range there, with the gateway as next hop?
- A UDR overriding it, NSGs on both sides, and the guest firewall.
- The connection's metrics or byte counters, to see whether anything crosses the tunnel at all.

In my incident the status was misleading for about three minutes, so I wouldn't trust it alone.

**Q: The connection says NotConnected. What do you check?**
- Both directions exist.
- The shared keys match.
- The IKE version and IPsec policy match.
- The gateways are the same VPN type (route-based).
- The address spaces don't overlap.

Provisioning state won't help: everything said Succeeded during my key mismatch.

**Q: Why did the branch's default NSG rule allow traffic from the hub?**
The `VirtualNetwork` service tag covers the VNet's own range, peered VNets, and ranges reached through its gateway. `AllowVnetInBound` therefore admitted the hub. The API didn't expand the tag for me, so I'm inferring that from the working traffic.

**Q: What is gateway transit, and why didn't you use it?**
It lets peered spokes use the hub's gateway: allow gateway transit on the hub side of the peering, use remote gateways on the spoke side. Microsoft documents it as unsupported on the Basic SKU, and I was on Basic for cost. Azure still accepted the setting, which I recorded as a finding and reverted.

**Q: How did you keep the shared key secret?**
I typed the first key into the portal and never recorded it. In the incident I generated random keys in PowerShell memory, set them with the CLI, and compared them only by SHA-256 hash. In the Bicep file the key is a `@secure()` parameter. In production it would come from Key Vault.

## Practice (answer out loud, without notes)

### The network and the portal build
Answer these out loud, without notes:

1. You add a third spoke. What exactly changes in the code, and what does what-if show?
2. Spoke-to-spoke traffic through the hub NVA fails. Name three things you'd check, in order.
3. Why does the hub's SSH session to the spoke work without an inbound rule on the hub?
4. A teammate says, "What-if was clean, so the deployment is safe." What do you tell them?
5. What's the difference between an NSG on a subnet and an NSG on a NIC, and why was having both a problem here?
6. How would you get Lab 2's portal build to stop drifting in the future?
7. A VM's effective routes show the next hop as `None` for a destination. What does that mean?

#### Model answers

Check your own answers against these. Don't memorize them; an answer recited word for word sounds rehearsed.

1. A third spoke. One new object in the `spokes` array: a name, a non-overlapping address space, and a workload subnet prefix. What-if shows the new VNet, its NSG, its route table, the spoke-to-hub peering, and a new hub-to-spoke peering, with no changes to the existing spokes. That's the point of the module.

2. Spoke-to-spoke through the NVA fails. First, effective routes on the source NIC: is the next hop the NVA's IP, and is the route active? Second, the NVA itself: IP forwarding enabled on its NIC in Azure, and forwarding enabled in the guest OS. Both are needed. Third, NSGs on the path: the spoke NSGs and the NVA's subnet NSG must allow the forwarded traffic, using IP flow verify to name the rule. Also check that the peerings allow forwarded traffic.

3. SSH without an inbound rule on the hub. NSGs are stateful. The hub opened the connection, so the return traffic for that session is allowed automatically. A new connection started by the spoke would need an inbound rule, and my test matrix proves it's blocked.

4. "What-if was clean." What-if predicts which properties will change; it doesn't check every service rule. My peering rename looked like two clean creates and still failed with `AnotherPeeringAlreadyReferencesRemoteVnet`. A clean what-if is necessary, not sufficient. You still verify after deploying.

5. Subnet NSG vs. NIC NSG. A subnet NSG applies to everything in the subnet; a NIC NSG applies to one VM. Inbound traffic is evaluated against the subnet NSG, then the NIC NSG, and both must allow it. Attaching the same NSG at both levels adds no security, just duplicate evaluation, and it doubles what you have to read in effective rules and IP flow verify. I removed the NIC association and kept the subnet one.

6. Stopping drift. Make code the source of truth: deploy only through Bicep, ideally through a pipeline with what-if on pull requests. Run a scheduled what-if that reports differences. Enforce standards with Azure Policy: required tags, allowed resource types. And limit who has write access in the portal.

7. Next hop `None`. Traffic matching that route is dropped. In my lab, the platform's `10.0.0.0/8 -> None` route would have dropped traffic to the peered VNet if the more specific `/16` peering route weren't there. A route to `None` usually means a missing peering, or a user-defined route that deliberately blackholes traffic.

### Load balancer and Bastion
1. Your probe uses TCP 443 instead of HTTP. What failure would it miss?
2. You need SSH from Bastion to every spoke. Where do you put the rule, and what's its source?
3. Why can't a backend VM reach its own load balancer frontend, and how would you work around it?
4. The load balancer works, but the VMs can't install updates. Why, and what are two fixes?

#### Model answers

1. A TCP probe only checks that something accepts the connection. A hung or broken application that still holds the port open stays "healthy". An HTTP probe needs a 200 from the path.
2. In each spoke's NSG, which in my code means the shared spoke module, so every spoke gets it. Source: the `AzureBastionSubnet` prefix, TCP 22, above the VirtualNetwork deny.
3. Hairpinning isn't supported. A flow that hashes back to the same backend fails. Call the local service directly, or put the client tier in a different backend.
4. Private subnets and a spoke default route to an appliance that isn't deployed, so there's no outbound path. Fixes: a NAT gateway on the subnet, or a real firewall or appliance at the route's next hop.

### DNS
1. You add spoke2. What must you add so its VMs resolve `hubspoke.internal`, and would they auto-register?
2. An on-premises server needs to resolve `hubspoke.internal`. What Azure component do you add?
3. A VNet uses custom DNS servers (two VMs running DNS). Will the private zone link still work for its VMs?

#### Model answers

1. A link from `hubspoke.internal` to vnet-spoke2. Registration only if that link enables it, and only if vnet-spoke2 doesn't already have a registration link to another private zone.
2. Azure DNS Private Resolver, with an inbound endpoint in the hub, and a conditional forwarder on the on-premises DNS pointing at it.
3. Only if the custom DNS servers forward to 168.63.129.16 from a VNet that's linked to the zone. The link applies to queries that reach Azure DNS, not to the VMs directly.

### VPN
1. A spoke1 VM must reach the branch. What has to change?
2. The tunnel shows Connected, but the branch can't reach spoke2. Why, even with gateway transit on?
3. Your manager wants an alert when the VPN drops. What do you alert on, given what you saw?

#### Model answers

1. A gateway SKU that supports transit (VpnGw1 or larger). Then allow gateway transit on the hub peering and use remote gateways on the spoke peering. The branch also needs a route back to the spoke's range: BGP, or a site-to-site connection whose local network gateway lists the spoke ranges.
2. The branch doesn't know the spoke's address range. A VNet-to-VNet connection exchanges only each VNet's own address space, so the spoke ranges must be advertised (BGP) or added to a local network gateway. Also check the spoke's NSG: the VirtualNetwork tag only includes what is actually reachable.
3. The connection's status and the gateway's tunnel metrics, such as tunnel bandwidth or bytes, with a short evaluation window. In my test the status lagged about three minutes, so expect that delay. A synthetic check, such as Connection Monitor between two VMs, catches it from the traffic side.

## Honest limits
- It's a lab: two spokes in Lab 1, one hub and one spoke with two VMs in Lab 2. Lab 9's VPN used the cheapest gateway SKU for about an hour and a half.
- No appliance is deployed in the hub, so the UDRs show intent but weren't traffic-tested (Lab 3 confirmed the spoke VMs have no egress because of it). A route break/fix scenario is the next planned exercise.
- Lab 2 was torn down on 11-01-2026. A fresh rebuild from `lab2/main.bicep` is expected to work but hasn't been tested.
- The peering rename needed a manual delete, because incremental mode doesn't delete.

Per lab:
- Load balancer and Bastion: ran for about 3 hours; plain HTTP on 443, not TLS; one test client; the load balancer was built in the portal and its Bicep only what-if checked; the hub `snet-shared` still has no NSG.
- DNS: about 40 minutes of VM time and one incident; no hybrid DNS; the public zone wasn't delegated; the CNAME behaviour on the authoritative server is a hypothesis.
- VPN: one evening, Basic SKU, same region, Azure on both ends, no BGP and no real on-premises device; gateway transit was accepted but never tested with traffic; only one of the two connection resources counted bytes, and I didn't find out why.

## What I'd do next
- Add an NSG to the hub `snet-shared` (the gap Lab 3 exposed), and allow SSH only from the Bastion range
- Deploy the Lab 3 load balancer from `lab3/lb.bicep` in a clean rebuild, with tags, and serve real TLS on 443
- Configure VM auto-shutdown on the Lab 2 VMs as an independent guard against forgotten compute
- Enforce required tags with Azure Policy instead of tagging disks by hand
- Add a GitHub Actions workflow that runs `what-if` on pull requests
- Move the address plan into a `.bicepparam` file for per-environment deployments
- Deploy the `vms.bicep` VM layer to demonstrate spoke-to-spoke routing through the hub NVA and IP forwarding, then deliberately break a route (for example, IP forwarding off on the NVA, or a wrong next hop), diagnose it with effective routes and Network Watcher, and fix it through code. This is the one roadmap scenario not yet done: Lab 2 broke NSGs and peering, not routes
- Test a fresh rebuild of Lab 2 from `lab2/main.bicep` and record it as evidence
- Rebuild Lab 9 with a VpnGw1 hub gateway and gateway transit, add a spoke VM, and prove spoke-to-branch traffic through the hub gateway (with BGP, so the branch learns the spoke ranges)
- A site-to-site connection with a local network gateway and a custom IPsec/IKE policy, as the closer match to a real office link
- Separate the Lab 2 and `vms.bicep` resource groups so each lab can be torn down independently (also a chance to practice moving resources between resource groups)

## AZ-104 objectives this covers
| Domain | Objective |
|---|---|
| Implement and manage virtual networking | Create and configure virtual networks and subnets |
| Implement and manage virtual networking | Create and configure virtual network peering |
| Implement and manage virtual networking | Configure user-defined network routes; interpret effective routes |
| Implement and manage virtual networking | Create and configure network security groups; evaluate effective security rules |
| Monitor and maintain Azure resources | Use Network Watcher (IP flow verify) to troubleshoot connectivity |
| Implement and manage virtual networking | Configure an internal Azure Load Balancer: frontend, backend pool, health probe, rule (Lab 3) |
| Implement and manage virtual networking | Configure Azure Bastion; configure private subnets (default outbound access) (Lab 3) |
| Implement and manage virtual networking | Configure Azure DNS: public and private zones, record sets, VNet links, auto-registration (Lab 5) |
| Implement and manage virtual networking | Create and configure a VPN gateway and VNet-to-VNet connections; troubleshoot a VPN connection (Lab 9) |
| Manage Azure identities and governance | Policy exemptions for a blocked resource type (Labs 3, 9) |
| Monitor and maintain Azure resources | Use metrics (`DipAvailability`) to monitor load balancer backend health (Lab 3) |
| Deploy and manage Azure compute resources | Interpret, modify, and deploy Bicep files; export a deployment as a template |
| Deploy and manage Azure compute resources | Manage VM sizes and power states (deallocated vs. stopped) |
| Manage Azure identities and governance | Implement and manage Azure Policy; apply and manage tags |
| Manage Azure identities and governance | Manage costs by using alerts and budgets |
