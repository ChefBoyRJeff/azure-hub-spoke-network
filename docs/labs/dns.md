# Lab 5: Azure DNS

[Back to the README](../../README.md)

11-05-2026 · Status: completed, verified, torn down the same day · Resource group: `rg-dns-lab` (zones, links, VMs), using the Lab 1 VNets

## Why I did it

Azure-provided DNS (168.63.129.16) resolves VM names only inside the same VNet. Peering doesn't share names, so a hub VM can't reach a spoke VM by name. Private DNS zones solve that through VNet links. Name resolution is also the first suspect in most connectivity tickets, so the lab includes an incident: a deleted link, and how to prove it from the DNS answer itself. A public zone covers the other half of Azure DNS: records the internet can query, and what delegation means.

## Architecture

```mermaid
flowchart LR
  subgraph HUB["vnet-hub"]
    H["vm-dns-hub 10.0.1.30"]
  end
  subgraph S1["vnet-spoke1"]
    S["vm-dns-spoke1 10.1.1.30"]
  end
  subgraph PZ["Private zone hubspoke.internal"]
    R1["vm-dns-hub A 10.0.1.30<br/>(auto-registered, TTL 10)"]
    R2["vm-dns-spoke1 A 10.1.1.30<br/>(manual, TTL 300)"]
    R3["app CNAME -> vm-dns-spoke1"]
  end
  HUB -->|"link-hub: registration ON"| PZ
  S1 -->|"link-spoke1: resolution only"| PZ
  HUB <-->|"peering (does not share names)"| S1
  subgraph PUB["Public zone hubspoke-7m2p9q.com (not delegated)"]
    W["www A 203.0.113.10 · app CNAME www · @ TXT"]
  end
  PC["Admin PC"] -->|"Resolve-DnsName -Server ns1-01.azure-dns.com"| PUB
  PC -.->|"8.8.8.8: does not exist"| X["Public internet"]
```

| Design choice | Reason |
|---|---|
| Zone name `hubspoke.internal` | ICANN reserved `.internal` for private networks, so it can't clash with a real public domain |
| Hub link with registration, spoke1 link resolution only | Shows both link types. A VNet can have a registration link to only one private zone; spoke VMs then need manual records |
| Manual A record + CNAME (`app`) | Non-VM names and friendly service names; clients follow the CNAME, so the target can change without touching them |
| Public zone not delegated | No domain purchase. Query Azure's name servers directly to prove the zone works, and 8.8.8.8 to show the delegation gap |
| `203.0.113.10` | TEST-NET-3 (RFC 5737): a documentation range, never a real server |

## Results

| Test | Result | Evidence |
|---|---|---|
| Baseline, no zone | Each VM's own name resolved (from the local host database, `fe80::` IPv6, not DNS). The other VM: NOT FOUND both ways | `lab5-01` |
| Auto-registration | `vm-dns-hub A 10.0.1.30` appeared on its own, `isAutoRegistered=True`, TTL 10 | `lab5-01` |
| Resolution-only link | No record for `vm-dns-spoke1` until added by hand; then both VMs resolved all names, and `app` showed the CNAME -> A chain | `lab5-01`, `lab5-02` |
| Resolver | VMs query 127.0.0.53 (systemd-resolved stub, which caches), which forwards to 168.63.129.16 | `lab5-02` |
| Public zone | Azure's name server answered A, CNAME, TXT and SOA. 8.8.8.8: "does not exist" for the same names | `lab5-04` |
| Name servers | 4 servers in 4 different TLDs (`.com`, `.net`, `.org`, `.info`), so one TLD's outage can't take the zone down | `lab5-04` |
| Authoritative CNAME answer | An A query for `app` returned only the CNAME. Following it is the recursive resolver's job (hypothesis) | `lab5-04` |
| Code vs. live | `lab5/dns.bicep`: 9 of 9 NoChange on the first what-if | `lab5-05` |
| Deallocate the auto-registered VM | Its A record was gone within 30 s | `lab5-06` |
| Delete it | Still absent; no manual DNS change at any point | `lab5-06` |

## Incident: "the spoke can't resolve the hub's names"

Change. `link-spoke1` was deleted in the portal (activity log 18:10:06).

Symptom and diagnosis. The same three queries, from the spoke VM and from the hub VM as a control:

| Query (from the spoke unless noted) | Through the VM stub (cached) | Direct to 168.63.129.16 |
|---|---|---|
| `vm-dns-hub` (TTL 10) | NXDOMAIN, SOA `a.root-servers.net` | NXDOMAIN, SOA `a.root-servers.net` |
| `app` (TTL 300) | NOERROR, CNAME -> A (from the cache) | NXDOMAIN, SOA `a.root-servers.net` |
| `not-a-record` (deliberate control) | NXDOMAIN, SOA `a.root-servers.net` | NXDOMAIN, SOA `a.root-servers.net` |
| Hub: `not-a-record` | NXDOMAIN, SOA `azureprivatedns.net` | NXDOMAIN, SOA `azureprivatedns.net` |

The deciding evidence is the NXDOMAIN authority section. From the spoke, the public DNS root answered, so the query never saw the private zone. From the hub, the private zone answered "no such name". The same error code had two different meanings.

Hypotheses:
- H1, a record was deleted: ruled out. All 4 records were still in the zone.
- H2, the VNet's DNS servers changed: ruled out. Still Azure-provided.
- H3, the zone was no longer linked to vnet-spoke1: confirmed. Only `link-hub` was listed.

Fix. Re-created `link-spoke1` (resolution only) in the portal. Every query recovered at once, and the private zone answered `not-a-record` again.

Caching makes incidents look inconsistent. During the outage, `app` (TTL 300) still worked from the spoke's cache, while `vm-dns-hub` (TTL 10) failed at once. In a real ticket that shows up as "some names work and some don't". Querying 168.63.129.16 directly bypasses the VM's cache.

## What went wrong along the way

| Finding | Cause | Change |
|---|---|---|
| The baseline "own name resolves" wasn't DNS | Ubuntu answers its own hostname from the local host database (`fe80::`) | Reported accurately; test peer names, not the VM's own name |
| I predicted the resolver as 168.63.129.16 | VMs use the local stub 127.0.0.53, which forwards to it | Query both in every test |
| Blank values in the first public-zone output | PowerShell: inside a `switch`, `$_` is the switch input, not the record | Assign the record to a variable before the `switch` |
| The activity log showed the link delete late, and the re-create not at all | Activity log lag | Timings come from the tests, not the log |
| The VNet DNS suffix (`...internal.cloudapp.net`) appeared in evidence | It's a per-VNet identifier | Masked before commit |

## Evidence

| File | Contents |
|---|---|
| `lab5-00-preflight.txt` | Providers, existing zones, policy, VNet DNS settings, free IPs, quota, budgets |
| `lab5-01-build.txt` | VMs, the no-zone baseline, zone and link configuration, auto-registered record, first lookups |
| `lab5-02-records.txt` | Manual A and CNAME records, `dig` from both VMs |
| `lab5-03-incident-link-removed.txt` | The incident: the authority-section diagnosis, hypotheses, fix, recovery |
| `lab5-04-public-zone.txt` | Public zone, name servers, direct queries, 8.8.8.8 comparison |
| `lab5-05-bicep-whatif.txt` | What-if of `lab5/dns.bicep` (9 NoChange) |
| `lab5-06-teardown.txt` | Auto-registration lifecycle (deallocate, delete), teardown, verification |

## Teardown and cost

`rg-dns-lab` was deleted: both zones, both links, both VMs, and the NICs and disks. After teardown: 0 DNS zones and 0 VMs in the subscription. The Lab 1 network still has its 7 resources, uses Azure-provided DNS, and has no IPs in use.

Cost estimate, not a billed figure:
- two D2als_v6 for about 40 minutes: about $0.10
- DNS zones: about $0.50 per zone per month list price; I haven't confirmed whether same-day deletion is prorated
- queries: negligible

## Limitations

- No hybrid DNS. No Private Resolver, no conditional forwarding from on-premises, no custom DNS servers.
- Not delegated. The public zone was never live on the internet.
- spoke2 was never linked, so its VMs would not resolve `hubspoke.internal`. That was a deliberate gap, not tested.
- The CNAME behaviour is a hypothesis. I didn't confirm it against documentation.
