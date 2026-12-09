# Lab 2: bringing a portal build under code

[Back to the README](../../README.md)

Built by hand in the portal, then brought under code, fixed and tested with real traffic on 10-25-2026, and torn down on 11-01-2026. Everything was in its own resource group, `rg-hubspoke-vms`.

## Why I did it

Most real Azure environments weren't built from code. Someone clicked through the portal, it worked, and now nobody can say exactly how it's configured or rebuild it. This lab practices the "brownfield to Infrastructure as Code" workflow:

1. Build a small hub-and-spoke environment by hand in the portal and confirm it works.
2. Export it, decompile it to Bicep, and clean the result up until it describes the real environment exactly (verified with what-if).
3. Find what's wrong with the portal build, and fix each issue through code, one change at a time.
4. Prove the fixes with real traffic tests, not just configuration checks.

## Architecture

```mermaid
flowchart LR
  subgraph HUB["vnet-hub-lab2 · 10.20.0.0/16"]
    HS["snet-hub-shared · 10.20.1.0/24<br/>NSG: nsg-hub-lab2 (subnet)"]
    VMH["vm-hub-lab2 · 10.20.1.4<br/>Ubuntu 24.04 · B1s"]
    HS --- VMH
  end
  subgraph SPK["vnet-spoke-lab2 · 10.21.0.0/16"]
    SW["snet-spoke-workload · 10.21.1.0/24<br/>NSG: nsg-spoke-lab2 (subnet)"]
    VMS["vm-spoke-lab2 · 10.21.1.4<br/>Ubuntu 24.04 · B1s"]
    SW --- VMS
  end
  HUB <-->|"peer-hub-to-spoke / peer-spoke-to-hub"| SPK
```

| Design choice | Reason |
|---|---|
| No public IPs, no Bastion | Lower cost and attack surface. Bastion is also blocked by this subscription's cost policy. Tests run through Azure Run Command, which works through the VM agent rather than the internet |
| `defaultOutboundAccess: false` on both subnets | Private subnets: VMs have no implicit outbound internet access |
| Standard_B1s, SSH key only | Lowest-cost size available on this subscription (Basv2 quota is 0). Password authentication is disabled. Private keys stay on the local machine and are never in this repository |
| VMs stay deallocated between sessions | Removes compute cost while keeping the lab for reuse |

All Lab 2 resources lived in `rg-hubspoke-vms` and carried the tag `lab=lab2`. The resource group was deleted on 11-01-2026.

## Step A: from the portal to code

| Step | Result | Evidence |
|---|---|---|
| Inventory the portal build | 12 resources: 2 VNets, 2 NSGs, 2 NICs, 2 VMs, 2 OS disks, 2 SSH public key resources. No public IPs | `lab2-inventory.txt` |
| Export the resource group and run `az bicep decompile` | 18 errors (10× BCP062, 6× BCP080, 2× BCP079) and 2 linter warnings | `lab2-01-decompile.txt` |
| Clean up by hand into `lab2/main.bicep` | Builds cleanly | `lab2/main.bicep` |
| What-if against the live environment | 0 creates, 0 deletes. VMs and NSGs unchanged. All "modify" lines are service defaults or read-only fields (noise) | `lab2-02-whatif-asis.txt` |

Why decompile failed: the exported template declared subnets and peerings twice: inline inside each VNet and again as separate child resources. The two copies referenced each other (BCP080 cycles, BCP079 self-references), and resources pointing at the broken declarations then failed too (BCP062). The fix was to keep subnets inline, keep peerings as separate child resources, and build the NIC subnet IDs from the VNet ID.

`lab2-inventory.txt` also preserves a real tooling failure from that first attempt. JMESPath filters such as `[?contains(name,'lab2')]` broke when passed through `az.cmd` on Windows (`] was unexpected at this time`). The working approach, used in every later command, is to return JSON and filter in PowerShell with `ConvertFrom-Json | Where-Object`.

## What was wrong with the portal build

| # | Finding | Impact | Root cause | Fix | Verified by |
|---|---|---|---|---|---|
| 1 | The same NSG was attached to both the subnet and the NIC | No added security. Every rule is evaluated twice, and effective-rule and IP flow verify output shows two layers for one policy, which confuses troubleshooting | Likely cause (not confirmed): in the VM wizard's Networking tab, the NIC network security group option was pointed at the same NSG that was already attached to the subnet | B.1: removed the NIC association in Bicep; the subnet NSG remains | `lab2-03` to `lab2-06`; effective NSGs in `lab2-16` |
| 2 | Peering names were swapped. The hub VNet held `peer-spoke-to-hub` | Names that describe the wrong direction send troubleshooters to the wrong side | Likely cause: manual naming during portal creation. The Add peering dialog asks for both link names (this VNet's and the remote VNet's) on one screen, which makes them easy to swap | B.3: deleted both peerings with the CLI, then recreated them from Bicep with correct names | `lab2-10` to `lab2-15`; routes in `lab2-16` |
| 3 | No tags on any resource | Lab 2 cost couldn't be separated from other resources in Cost Management | Tags were never entered in the portal | B.2: standard tag set plus `lab=lab2` via Bicep; disks and SSH keys tagged with a CLI merge | `lab2-07` to `lab2-09` (12 of 12 tagged) |
| 4 | NSGs contained only the default rules | `AllowVnetInBound` allowed all traffic from the peered VNet. An initial manual TCP 8080 test from the portal build succeeded for this reason (that test wasn't captured as evidence) | Portal-created NSGs start with defaults only | B.5: least-privilege inbound rules on both NSGs, ending in an explicit `Deny-VNet-Inbound` at priority 4000 | Before: IP flow verify in `lab2-16` names `AllowVnetInBound`. After: `lab2-19` (rules) and `lab2-21` (8 of 8 PASS, including TCP 8080 blocked) |

Prevention: build from code first. Where portal builds happen, export and what-if them against a standard. Enforce tags with Azure Policy (for example *Require a tag on resources*), because tags don't inherit from a VM to its disks.

## Step B: fixing it through code

Each fix followed the same loop: capture "before" evidence -> edit Bicep -> what-if -> compare it with the previous what-if -> deploy -> verify. Comparing what-ifs line by line is what separates real changes from noise. In B.1, the only new lines were the two `- networkSecurityGroup` removals.

| Milestone | Change | Deploy time | Result |
|---|---|---|---|
| B.1 | Remove the NIC-level NSG association | 24 s | Both NICs `[]`; subnet NSGs still attached; peerings unaffected |
| B.2 | Add tags (8 resources in Bicep, 4 by CLI merge) | 4 s | 12 of 12 tagged, 0 missing |
| B.3 | Fix the peering names | 3 s | Correct names, Connected / FullyInSync; drift check shows 0 creates and 0 deletes |
| B.4 | Connectivity retest with real traffic | 5.2 min VM runtime | All tests passed (below) |
| B.5 | Least-privilege NSG rules (finding 4); test script v2 with negative tests | 4 s; 5.7 min VM runtime | 8 of 8 PASS (below) |

The VMs stayed deallocated through every configuration change. Deploying unchanged VM definitions doesn't start a deallocated VM.

## Controlled failure: what-if isn't validation

A resource can't be renamed in Azure, so "rename a peering" means delete and recreate. Bicep in Incremental mode never deletes resources, so changing the names in code tries to add two new peerings next to the old ones.

| Test | Result | Evidence |
|---|---|---|
| What-if with new names, old peerings still present | 2 creates, 0 deletes, no warning. It also showed a misleading `~ name: "peer-spoke-to-hub" => "peer-hub-to-spoke"` line that looks like a rename but isn't a deployment action | `lab2-11` |
| Deploy anyway (deliberately) | Failed: `AnotherPeeringAlreadyReferencesRemoteVnet` for both sides. A VNet can't have two peerings to the same remote VNet | `lab2-11a` |
| State after the failure | Old peerings still Connected; no partial or failed peering left behind | `lab2-11b` |
| Delete the hub-side peering first | The spoke side immediately showed `Disconnected`: one half of a pair, no traffic | `lab2-12` |
| Delete the spoke side, what-if, deploy | Both peerings recreated with correct names; drift check clean | `lab2-13` to `lab2-15` |

Lesson: what-if predicts property changes. It doesn't check service rules such as "one peering per remote VNet." A clean what-if is necessary but not sufficient. And when a change needs a delete, the delete should be an explicit, reviewed step rather than something the deployment does by surprise.

## Connectivity check (B.4)

The first version of `lab2/Test-Lab2Connectivity.ps1` started both VMs, ran positive tests, and deallocated both VMs in a `finally` block. (See the [incident](#incident-an-interrupted-test-left-a-vm-running) for why `finally` reduces but doesn't remove the risk of leaving compute running.) These results are from before B.5, with default NSG rules:

| Test | Result |
|---|---|
| Effective NSGs | One NSG per NIC, associated through the subnet (confirms fix 1) |
| Effective routes | Hub: `10.21.0.0/16 -> VNetPeering`. Spoke: `10.20.0.0/16 -> VNetPeering`. Both Active (confirms fix 2) |
| Hub -> spoke | 4/4 ping replies (about 2 ms), TCP 22 succeeded |
| Spoke -> hub | 4/4 ping replies, TCP 22 succeeded |
| IP flow verify (hub -> spoke TCP 22) | `Allow` by `defaultSecurityRules/AllowVnetInBound` |
| Cleanup | Both VMs deallocated; 5.2 minutes from start to deallocation |

Evidence: `lab2-16-connectivity-retest.txt`

Two things the route table shows:

- Longest prefix match. The platform also installs `10.0.0.0/8 -> None` (drop). Traffic to 10.21.1.4 matches both that route and `10.21.0.0/16 -> VNetPeering`. The more specific /16 wins. Without the peering, the /8 drop route would apply and packets would be silently discarded.
- A route isn't a path. `0.0.0.0/0 -> Internet` is listed, but with `defaultOutboundAccess: false` and no public IP or NAT gateway, the VMs still have no outbound internet access.

## Least-privilege NSGs and the test matrix (B.5)

Both NSGs now override `AllowVnetInBound` (priority 65000) with an explicit deny at priority 4000, and allow only what the design needs. Spokes don't manage the hub.

| NSG | Priority | Rule | Allows |
|---|---|---|---|
| Spoke | 100 | Allow-SSH-From-Hub-Shared | TCP 22 from 10.20.1.0/24 |
| Spoke | 110 | Allow-ICMP-From-Hub | ICMP from 10.20.0.0/16 |
| Spoke | 120 | Allow-Intra-Subnet | Anything within 10.21.1.0/24 |
| Spoke | 4000 | Deny-VNet-Inbound | Denies all other VirtualNetwork traffic |
| Hub | 100 | Allow-ICMP-From-Spoke | ICMP from 10.21.0.0/16 |
| Hub | 120 | Allow-Intra-Subnet | Anything within 10.20.1.0/24 |
| Hub | 4000 | Deny-VNet-Inbound | Denies all other VirtualNetwork traffic |

NSGs are stateful, so return traffic for the hub's SSH sessions to the spoke is allowed without an inbound rule on the hub. The address prefixes are defined once as variables and shared by the VNets and the NSG rules. What-if confirmed that this refactor changed no VNet addresses (`lab2-17`).

Test script v2 encodes the expected result of every test and reports PASS or FAIL. A security change needs negative tests: proof that traffic that should be blocked actually is.

| # | Test | Expected | Actual |
|---|---|---|---|
| 1 | Hub -> spoke ping | open | open |
| 2 | Hub -> spoke TCP 22 | open | open |
| 3 | Hub -> spoke TCP 8080 | blocked | timed out (closes the original 8080 finding) |
| 4 | Spoke -> hub ping | open | open |
| 5 | Spoke -> hub TCP 22 | blocked | timed out |
| 6 | IP flow verify: TCP 22 into spoke | Allow / Allow-SSH-From-Hub-Shared | match |
| 7 | IP flow verify: TCP 8080 into spoke | Deny / Deny-VNet-Inbound | match |
| 8 | IP flow verify: TCP 22 into hub | Deny / Deny-VNet-Inbound | match |

Result: 8 of 8 PASS (`lab2-21`).

A blocked TCP test passes only on a timeout. An NSG deny silently drops packets, so the client times out. "Connection refused" means the packet reached the VM and nothing was listening, so the NSG allowed it. Counting both as "blocked" would hide a misconfigured NSG behind a closed port.

`lab2-20` is the same traffic run with the v1 script after B.5. Its heading says "expect success" for spoke -> hub TCP 22, but the correct result under B.5 is the timeout it recorded. That gap is why v2 puts expectations in the test instead of in the reader's head.

A second security layer the raw JSON revealed. Each NIC's effective rules include a second entry associated with `networkManager`, not a subnet or NIC. It points to an `adminNetworkSecurityGroups` resource holding one rule, `DefaultIPv6OutboundDeny` (priority 0, Deny, to specific Azure IPv6 addresses). This is an Azure Virtual Network Manager security admin rule. Admin rules are evaluated before NSGs, and an NSG can't override them. It wasn't created in this lab and has a system-style name, so it appears to be platform-applied (not confirmed). It only affects outbound IPv6, so it has no effect on these tests. Raw data: `lab2-21-connectivity-matrix-b5-effective-nsg-raw.txt`.

## Incident: an interrupted test left a VM running

| | |
|---|---|
| Symptom | After a test run was stopped with Ctrl+C, a power-state check showed `vm-hub-lab2: VM running` and `vm-spoke-lab2: VM deallocated` |
| Evidence | The run's log ended at `Starting vm-hub-lab2...` then `Deallocating vm-hub-lab2...`, with no further lines. That partial log was deleted as a duplicate run, so this record is written from the session, not an evidence file |
| Root cause | Ctrl+C arrived while `az vm start` was running. PowerShell moved to the `finally` block, but the start request had already reached Azure, so the VM kept starting. The cleanup's own `az vm deallocate` was then interrupted before it finished |
| Remediation | Ran `az vm deallocate` by hand and confirmed both VMs showed `VM deallocated`. About 2 minutes of one B1s VM, a fraction of a cent |
| Prevention | Check the power state after any interrupted run. Treat the budget alert as a slow backstop, not a stop. Planned: VM auto-shutdown as an independent guard |

Lesson: `finally` makes cleanup the default, but cleanup can be interrupted too. A safety mechanism should be verified, and it shouldn't be the only one.

## Rebuilding it

Lab 2 was deleted on 11-01-2026, including its SSH public key resources, so the original keys can't be read back from Azure. A rebuild uses a new key pair. `lab2/main.bicep` creates every resource from scratch (the OS disks use `createOption: 'FromImage'`), so it's expected to work as a fresh deployment. This hasn't been tested yet; run what-if first and expect about 12 creates.

```powershell
# New SSH key pair (the private key stays in your profile; never commit it)
ssh-keygen -t rsa -b 4096 -f $HOME\.ssh\lab2 -N '""'
$key = Get-Content $HOME\.ssh\lab2.pub -Raw

az group create -n rg-hubspoke-vms -l eastus
az deployment group what-if -g rg-hubspoke-vms --template-file lab2\main.bicep `
  --parameters hubSshPublicKey="$key" spokeSshPublicKey="$key"
az deployment group create  -g rg-hubspoke-vms --template-file lab2\main.bicep `
  --parameters hubSshPublicKey="$key" spokeSshPublicKey="$key"

# Deallocate immediately: the VMs start on creation
az vm deallocate --ids $(az vm list -g rg-hubspoke-vms --query "[].id" -o tsv)

# Test matrix (billable for a few minutes; deallocates at the end). Use a new file name each run.
.\lab2\Test-Lab2Connectivity.ps1 -OutFile docs\evidence\lab2-NN-connectivity-matrix.txt

# After ANY run, and always after an interrupted one: confirm both VMs show "VM deallocated"
az vm list -d -g rg-hubspoke-vms --query "[].{name:name,power:powerState}" -o table
```

Note: Project 2's alert rules targeted these VMs and were deleted after the teardown. Redeploy Project 2's Bicep after rebuilding if you want the alerts back.

## Evidence

| File | Contents |
|---|---|
| `lab2-inventory.txt` | Initial inventory of the portal build, including the first failed JMESPath attempt |
| `lab2-01-decompile.txt` | Decompile output: 18 errors, 2 warnings |
| `lab2-02-whatif-asis.txt` | Baseline what-if: the code matches the live state |
| `lab2-03` to `lab2-06` | B.1: NIC NSG before, what-if, deploy, verify |
| `lab2-07` to `lab2-09` | B.2: tags what-if, deploy, verify (12 of 12) |
| `lab2-10`, `lab2-11` | B.3: peerings before; what-if with old peerings present |
| `lab2-11a`, `lab2-11b` | Controlled failure and state afterward |
| `lab2-12` to `lab2-15` | Deletion (including the `Disconnected` state), what-if, deploy, verify and drift check |
| `lab2-16-connectivity-retest.txt` | B.4 (default NSG rules): effective NSGs and routes, ping and TCP tests, IP flow verify, deallocation |
| `lab2-17` to `lab2-19` | B.5: NSG what-if, deploy, rules by priority |
| `lab2-20-connectivity-b5-v1-script.txt` | B.5 traffic run with the v1 script (its "expect success" heading predates B.5) |
| `lab2-21-connectivity-matrix-b5.txt` | B.5 test matrix: 8 of 8 PASS |
| `lab2-21-...-effective-nsg-raw.txt` | Raw effective-NSG JSON, including the security admin rule |
| `teardown-lab2-2026-11-01.txt` | Teardown: peering safety check, resource group deletion, Lab 1 network unchanged (7 resources before and after) |

## Cost and teardown

| Item | Policy |
|---|---|
| VMs | Were kept deallocated and started only for tests, through the retest script that always deallocates. Deleted 11-01-2026 |
| OS disks | Billed while deallocated, about $5/month combined (estimate). Kept for reuse by Projects 2 and 5, then deleted 11-01-2026 |
| Retest cost | About 5 minutes of two B1s VMs (under $0.01) |
| Not used | Public IPs, Bastion, NAT gateway, paid monitoring, Azure Backup, Site Recovery |

Full teardown (done on 11-01-2026, after a check that no `rg-hubspoke-lab` VNet peered into this group; see [evidence](../evidence/teardown-lab2-2026-11-01.txt)):

```bash
az group delete --name rg-hubspoke-vms --yes
```

> This deletes everything in `rg-hubspoke-vms`, including the SSH public key resources. `vms.bicep` also targets this resource group, and its header comment says to delete the group to tear down. Run `az resource list -g rg-hubspoke-vms -o table` and review what's there before deleting.

## Limitations

- Cleanup can be interrupted. The test script deallocates in `finally`, but an interrupted run once left a VM running (see the incident). Auto-shutdown isn't configured yet.
- ICMP and TCP only. UDP wasn't tested, and IP flow verify doesn't test ICMP.
- Disk and SSH key tags are outside Bicep. What-if won't detect them being removed. Azure Policy is the intended control.
- `lab2/main.bicep` was written to describe the existing environment. It pins the original OS disk names and takes SSH keys as parameters. A fresh rebuild is expected to work with a new key pair (see [Rebuilding Lab 2](#rebuilding-it)) but hasn't been tested since the teardown.
- The rename needed an imperative step. Incremental mode can't delete. Complete mode or deployment stacks could, but they would need careful scoping in a resource group shared with other work.
- The security admin rule's origin is unconfirmed. It appears to be platform-applied. Its effect (outbound IPv6 only) was read from the raw JSON, not tested.
- No flow logs or monitoring were enabled (cost). They're planned in the monitoring project.
