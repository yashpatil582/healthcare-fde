# Client Update — Data Platform Assessment

**To:** Healthcare leadership
**Re:** The reporting, AI, and performance issues you raised
**Bottom line:** The problems trace back to a small number of root causes in the data coming from the newly onboarded systems. They are now well understood, and the core fixes are already built and verified.

---

## What you told us was happening

1. Dashboards didn't match the source systems, and patient counts kept changing.
2. The AI tool's recommendations were sometimes inaccurate.
3. The nightly process slowed from 45 minutes to more than 4 hours.

These felt like three separate problems. They are mostly **one underlying problem**: the data arriving from the onboarded systems contains duplicates, gaps, and records that don't line up with each other — and it was being loaded without consistent checks.

---

## What we found (in plain terms)

**Records were counted inconsistently.** The data contained many duplicate and blank records. Because different reports cleaned them up differently — or dropped them silently — the same question could return different answers. *This is why dashboards disagreed and counts fluctuated.*

**Claims and visits don't point to the same patient.** In nearly every case (roughly 24,900 claims), the patient named on a claim is *different* from the patient on the medical visit that claim is attached to. *This is why patient-level numbers can't be trusted depending on how a report is built.*

**The AI's source documents were empty of real information.** All 8,300 documents behind the AI tool contained the *same* placeholder sentence, with no descriptive tags. The AI had nothing meaningful to draw on. *This is why its recommendations were unreliable.*

**Some financial values were invalid.** Hundreds of claims carried negative dollar amounts that were never checked. *This can skew financial reporting.*

**Duplicates made the system work harder than necessary.** The duplicate and mismatched records forced the nightly process to do far more work each run. *This is the main reason it slowed to 4+ hours.*

---

## Business impact

- Reports — including counts and financials — could not be fully trusted.
- AI recommendations could not be relied on for decisions.
- Processing time and cost were rising and would worsen as data grows.

---

## What we've done

We rebuilt the data pipeline around one principle: **never silently lose a record, and make every report reconcile back to the source.**

- **Trustworthy reporting tables.** Clean, shared patient / visit / claim tables that every dashboard can use — so counts stop fluctuating and finally match the source.
- **Nothing dropped, everything visible.** Records that can't be used (e.g., missing a patient ID) are set aside in a clearly labeled holding area with the reason, rather than disappearing. Quality issues like the claim-visit mismatch and negative amounts are *flagged*, not hidden, so they're auditable.
- **AI data rebuilt from the clean tables.** We replaced the empty document set with accurate, well-described patient information, so the AI tool finally has something reliable to work from.
- **Faster, more predictable processing.** Removing the duplication that was driving the extra work, together with consistent up-front checks, should bring nightly runtimes back under control as the pipeline is deployed at full scale.



---

## Risks and things needing a decision

- **The claim-visit mismatch is a source-system issue.** We've made it visible and worked around it safely, but it's worth fixing upstream so it stops recurring — that's a separate effort with the source teams.
- **Set-aside records need a business call.** Records with no patient ID, for example, need your guidance on how they should be handled.
- **Future growth.** As volumes grow toward the projected scale (~50x current), the platform will need additional performance work (planned) to keep speed and cost in check.

---

## Indicative timeline

| Phase | Work | Status |
|---|---|---|
| Now | Data-quality checks, clean reporting tables, AI-ready data | **Complete & verified** |
| Next 1–2 weeks | Packaged deployment, automated monitoring, AI retrieval integration | In progress |
| Following weeks | Performance hardening for scale; upstream source-data fixes | Planned |

---

**In short:** the issues you raised are real, related, and understood — and the foundation that fixes them is already in place. The remaining work is about deployment, monitoring, scale, and addressing the source systems so these problems don't return.
