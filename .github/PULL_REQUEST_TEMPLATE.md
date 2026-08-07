## What changed

<!-- One or two sentences. -->

## Why

<!-- The problem being solved, not the diff restated. -->

## Plan output

<!-- CI comments the plan for each environment automatically. Call out anything
     surprising in it, especially resources being DESTROYED or REPLACED. -->

- [ ] I read the plan for **every** affected environment, not just dev
- [ ] Nothing is being replaced that I did not intend to replace

## How it was verified

<!-- Not "tests pass" -- what did you run, and against what? -->

---

## Checklist

- [ ] `make test` passes (fmt, validate, 104 assertions)
- [ ] `make lint` passes
- [ ] New variables are typed, described and validated

**If this adds or changes a module:**

- [ ] No `count` or `for_each` depends on a value from another module — those are
      unknown at plan time and Terraform refuses the whole plan
- [ ] Cross-variable constraints use `validation`, not a resource `precondition`
      (validation runs before resources, so the operator gets your message)
- [ ] `versions.tf` pins `required_version` and provider constraints
- [ ] Tests assert a *property* and explain the consequence in `error_message`
- [ ] Wired into `modules/platform` and covered by a composition test if it is
      part of the platform

**If this changes networking:**

- [ ] The database tier still has no default route
- [ ] Security group rules reference groups, not CIDRs
- [ ] Rules are separate resources, not inline `ingress`/`egress` blocks

**If this changes alarms or logging:**

- [ ] Every alarm sets `treat_missing_data` explicitly, with a reason
- [ ] Log retention is bounded (CloudWatch defaults to never expire)
- [ ] Latency alarms use a percentile, not an average

**If this affects cost:**

- [ ] Stated below, and `docs/cost.md` updated if it is material

## Cost impact

<!-- NAT gateways (~$33/mo each), interface endpoints (~$7/mo each per AZ),
     Multi-AZ RDS (roughly doubles instance cost), instance sizes.
     "None" is fine if it is true. -->

## Risk and rollback

<!-- What breaks if this is wrong? How would you notice? How would you revert?

     Note that `git revert` + re-apply does NOT recover data. If this touches
     RDS or S3, say what the recovery path actually is. -->
