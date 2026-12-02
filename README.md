# nf-namhub-processing

A proof of concept: take Sage Bionetworks' existing processing infrastructure — nf-core pipelines on Sage's Seqera Platform, with results indexed back into Synapse — point it at the kinds of sequencing data NAMHub centers deposit, and see how far it gets.

The data standing in for the real thing is public GEO deposits from two of the Complement-ARIE Technology Development Centers, covering five assays: scRNA-seq, bulk RNA-seq, bulk ATAC-seq, 10x Multiome and TempO-Seq. Each one runs through a pipeline Sage already runs or that nf-core publishes, and every run's QC is consolidated into a single MultiQC report.

The rule throughout: if Sage runs a pipeline, use it; if nf-core has one, use that; write new code only where neither covers the step. Four nf-core pipelines run unforked. The new code is one small Nextflow pipeline in this repository with three entries: `cell_qc` (per-cell thresholds over Cell Ranger output), `temposeq` (probe counting and EPA's QC metrics) and `report` (the cross-assay MultiQC report).

The question underneath it is how much of the QC a submitting center did by hand can be reproduced with tooling that already exists. This will probably never reach production, and if it does it will look different.

## Status

`nf-core/atacseq`'s test profile completes on Seqera under `-profile sage`, which is the whole launch path proven once: launch rights, compute environment, container pulls and bucket writes. Everything else is configured and unlaunched.

## Where things are

- **[running.md](running.md)** — the runs, what the workspace needs, where the inputs come from, and how each one is launched.
- **[plan.md](plan.md)** — the spec: what each phase runs, what new code it writes, what is out of scope, and the decisions behind it.

The coverage table — one row per step in the centers' QC recipes, against what this repository does — is held outside the repository, with the source material it was written from. Ask the maintainer for a copy.
