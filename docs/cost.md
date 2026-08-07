# Cost

All figures are `eu-west-1`, on-demand, as of early 2026, excluding data
transfer and request charges. They are **estimates for comparison**, not a quote.
Run `make cost ENV=<env>` with [Infracost](https://infracost.io) for real numbers
against your account.

## Summary

| | dev | staging | prod |
| --- | ---: | ---: | ---: |
| NAT gateways | $33 | $33 | **$99** |
| Compute | $8 | $30 | $195 |
| RDS | $13 | $52 | $265 |
| ALB | $17 | $17 | $17 |
| Interface endpoints | — | — | $65 |
| CloudWatch, S3, KMS | $5 | $8 | $20 |
| **Approximate total** | **$76** | **$140** | **$661** |

Production costs roughly 9x dev. Every part of that gap is a deliberate trade,
listed below.

## The single biggest lever: NAT gateways

**~$33/month each, plus ~$0.045 per GB processed.**

This is the line item that surprises people, and the per-GB processing charge
frequently exceeds the hourly one.

| Setting | Cost | What you get |
| --- | ---: | --- |
| `single_nat_gateway = true` | $33 | One AZ failure removes egress for *every* private subnet |
| `single_nat_gateway = false` | $99 (3 AZs) | An AZ failure affects only that AZ; no cross-AZ transfer charges |

dev and staging use one. Production uses three. For staging that is the one
structural concession to cost — the thing it stops you testing (AZ-independent
egress) is rarely what breaks.

**Free mitigation, already enabled:** the S3 gateway endpoint. Gateway endpoints
cost nothing and route S3 traffic over the AWS backbone instead of through NAT,
removing the per-GB charge entirely for artifact and backup traffic. There is
essentially never a reason to disable it.

## Interface VPC endpoints

**~$7.20/month per service per AZ, plus per-GB processing.**

Production enables five (`ssm`, `ssmmessages`, `ec2messages`, `logs`,
`monitoring`) across three AZs — call it $65/month.

Worth it when SSM and CloudWatch traffic is high enough that NAT processing
exceeds the endpoint cost, and when you want instances that need no internet
access at all. For dev and staging, NAT is cheaper.

## Compute

| Environment | Shape | Monthly |
| --- | --- | ---: |
| dev | 1 × t3.micro | ~$8 |
| staging | 2 × t3.small | ~$30 |
| prod | 3 × m7i-flex.large (min) | ~$195 |

Production deliberately avoids the `t` family. A burstable instance that
exhausts its CPU credits throttles hard, and the symptom looks exactly like an
application performance regression — which sends people debugging the wrong
thing for hours.

`min_size = 3` across three AZs is also a cost decision: losing one AZ leaves two
instances serving rather than one. Sizing for N and then losing one is how a
partial outage becomes a total one.

Scaling to `max_size = 12` under load would add ~$585/month at full stretch.

## RDS

| Environment | Shape | Monthly |
| --- | --- | ---: |
| dev | db.t4g.micro, single-AZ, 20 GiB | ~$13 |
| staging | db.t4g.small, **Multi-AZ**, 20 GiB | ~$52 |
| prod | db.m7g.large, **Multi-AZ**, 100 GiB | ~$265 |

**Multi-AZ roughly doubles the instance cost.** It buys automatic failover in
about 60 seconds instead of a restore measured in hours.

Staging keeps it despite the cost, deliberately: failover behaviour, the endpoint
DNS change and connection-pool recovery are precisely the things you want to have
already seen before production fails over at 3am.

Graviton (`t4g`, `m7g`) is ~20% cheaper than the equivalent x86 class for
comparable performance. There is no reason to use x86 for PostgreSQL.

Backups within the retention window are free up to the size of the database;
beyond that they are charged at snapshot rates. Production's 30-day retention is
the meaningful number — the window that matters is "how long before someone
notices a bad migration", which is usually longer than a week.

## ALB

**~$17/month base**, plus ~$0.008 per LCU-hour.

LCU charges scale with new connections, active connections, processed bytes and
rule evaluations. A low-traffic service pays close to the base rate; a busy one
can pay several times it. Effectively fixed across environments here.

## Storage and observability

| Item | Monthly |
| --- | ---: |
| S3 (artifacts + logs, small) | ~$1–5 |
| KMS keys | $1 each |
| CloudWatch logs ingestion | ~$0.57/GB |
| CloudWatch logs storage | ~$0.03/GB/month |
| CloudWatch alarms | $0.10 each (9 alarms ≈ $0.90) |
| CloudWatch dashboard | $3 (first 3 free) |
| VPC flow logs | Charged as CloudWatch ingestion |

**Log retention is where CloudWatch bills go wrong.** CloudWatch Logs defaults to
*never expire*, and this is the most common cause of a surprise bill. Every log
group this repository creates sets retention explicitly — 7 days in dev, 30 in
staging, 90 in production — and the observability module's variable validation
does not offer "never".

Flow logs with `traffic_type = ALL` on a busy VPC can become a significant line
item. They are on by default anyway, because the first thing an incident
responder asks for is flow logs, and they cannot be obtained retroactively — if
they were off during the incident, that traffic is simply gone.

## Reducing cost

**Destroy dev overnight.** It rebuilds in ~15 minutes, most of which is RDS.

```bash
make destroy ENV=dev
```

Saves ~$76/month for roughly 8 hours a day of actual use.

**Other levers, in rough order of value:**

| Change | Saving | Cost |
| --- | ---: | --- |
| `single_nat_gateway = true` in prod | ~$66/mo | AZ failure removes all egress |
| Disable interface endpoints in prod | ~$65/mo | SSM/logs traffic goes via NAT |
| Single-AZ RDS in staging | ~$26/mo | Cannot test failover before production does it |
| Shorter log retention | Varies | Less history during an investigation |
| Compute Savings Plan (1yr) | ~30% on EC2 | Commitment |
| RDS Reserved Instance (1yr) | ~40% on RDS | Commitment |

The last two are the largest real savings for a stable production workload and
cost nothing operationally. They are not expressible in Terraform, which is why
they are not in the code.

## Watching it

Every resource carries `Project`, `Environment` and `ManagedBy` tags via provider
`default_tags`, so Cost Explorer can group by environment without further work.
Production additionally carries `CriticalityTier = tier-1`.

Worth setting up separately:

```bash
# Budget alert per environment
aws budgets create-budget --account-id <id> --budget file://budget.json

# What is actually costing money this month
aws ce get-cost-and-usage \
  --time-period Start=2026-08-01,End=2026-08-31 \
  --granularity MONTHLY --metrics UnblendedCost \
  --group-by Type=TAG,Key=Environment
```

Budgets are deliberately not in this repository — they are an account-level
concern that usually belongs with the landing zone, not a workload.
