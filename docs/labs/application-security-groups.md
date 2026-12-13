# AZ-104 gap session: application security groups

[Back to the README](../../README.md)

12-11-2026 · Status: completed, verified, torn down 12-12-2026 · Resource group: `rg-az104-gaps` (its own two VNets, not the Lab 1 network)

## Why I did it

After my AZ-104 coverage review, application security groups (ASGs) were one of the few networking skills I had read about but never used. Every NSG rule in Lab 1 is written against address ranges. An ASG lets a rule say "clients may reach web servers on 8080" and leaves it to NIC membership to decide which VMs those are. I wanted to prove that membership alone opens and closes the path, without touching an IP address or a rule.

## What I built

`az104-gaps/core.bicep`, deployed once for the whole gap session (it also holds the VMs and storage the other repos' gap pages use):

| Piece | Detail |
|---|---|
| `vnet-gaps-app` 10.60.0.0/24, subnet `snet-app` | `vm-web` 10.60.0.4 in `asg-web`, `vm-client` 10.60.0.5 in `asg-clients`. No public IPs |
| `nsg-gaps-app` on the subnet | 100 `Allow-8080-Clients-To-Web`: source `asg-clients`, destination `asg-web`, TCP 8080 |
| | 110 `Deny-8080-Others-To-Web`: source `VirtualNetwork`, destination `asg-web`, TCP 8080 |
| `vnet-gaps-ops` | `vm-ops`, used by the monitoring and backup tests; not part of this test |

Rule 110 matters. Without it the default `AllowVnetInBound` at 65000 would let any VM in the VNet reach 8080, and removing `vm-client` from its ASG would change nothing.

All three VMs were B1s in zone 1 (zone 2 is restricted for B1s on my subscription, per the preflight). I reached them only with Run Command, using a throwaway SSH key the build script made in memory.

## Results

| Test | Result | Evidence |
|---|---|---|
| Build | what-if: 18 to create; deployed in 67 s | `gaps-01` |
| A1: `vm-client` in `asg-clients` -> `vm-web:8080` | `http=200` | `gaps-02` |
| Effective rules on `nic-vm-web` | The rule shows the ASGs as **resource IDs**, not the IP addresses behind them | `gaps-02` |
| A2: take `vm-client` out of `asg-clients` (IP and rules unchanged) | NIC shows no ASG, same IP 10.60.0.5. `Allow-8080-Clients-To-Web` **disappears** from `vm-web`'s effective rules. curl times out: `http=000`, exit 28 | `gaps-02` |
| A3: put it back | Rule back in the effective rules; `http=200` | `gaps-02` |

## What surprised me

- **Effective rules don't expand ASGs.** For a service tag like `VirtualNetwork`, effective security rules list the address ranges. For an ASG they list only its resource ID, so you can't read off which IPs a rule covers. To answer "is this VM covered?" you check the NIC's ASG membership instead.
- **An empty ASG takes the rule out of effective rules entirely.** With `vm-client` removed, `asg-clients` had no members, and the allow rule wasn't shown as "matching nothing"; it was gone from the list. When troubleshooting, a missing rule in effective rules can mean an empty ASG, not a deleted rule.

## Problems on the way

The first test run failed at A2: `az network nic ip-config update --remove applicationSecurityGroups 0` returned `index 0 doesn't exist on applicationSecurityGroups`, even though the NIC was in one ASG. I didn't work out why the CLI's generic `--remove` didn't see the list. The rerun read the NIC with `az rest`, set `applicationSecurityGroups` on the IP configuration, and wrote the whole NIC back (GET, then PUT). That worked both ways.

## Teardown

Everything in `rg-az104-gaps` was deleted on 12-12-2026, but the VNet, NSG and both ASGs needed a second pass: a NIC that should have been deleted with its VM was still holding the subnet and the ASGs. The details are in the compute lab, where the VM move that caused it is written up. Only the Recovery Services vault from the backup test is left, waiting out soft delete.

## Limitations

- One rule pair, one subnet. I didn't test ASGs across peered VNets or with more than one NIC per VM.
- `core.bicep` is the file exactly as deployed. It hasn't been redeployed since the teardown.
