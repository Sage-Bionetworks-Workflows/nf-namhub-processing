# nf-namhub-processing

A proof of concept: take Sage Bionetworks' existing processing infrastructure — nf-core pipelines on Sage's Seqera Platform, with results indexed back into Synapse — point it at the kinds of sequencing data NAMHub centers deposit, and see how far it gets.

The data standing in for the real thing is public GEO deposits from two of the Complement-ARIE Technology Development Centers, covering five assays: scRNA-seq, bulk RNA-seq, bulk ATAC-seq, 10x Multiome and TempO-Seq. Each one runs through a pipeline Sage already runs or that nf-core publishes, and every run's QC is consolidated into a single MultiQC report.

The rule throughout: if Sage runs a pipeline, use it; if nf-core has one, use that; write new code only where neither covers the step. Four nf-core pipelines run unforked. The new code is one small Nextflow pipeline in this repository with three entries: `cell_qc` (per-cell thresholds over Cell Ranger output), `temposeq` (probe counting and EPA's QC metrics) and `report` (the cross-assay MultiQC report).

The question underneath it is how much of the QC a submitting center did by hand can be reproduced with tooling that already exists. This will probably never reach production, and if it does it will look different.

## The runs

Everything runs in the `complementaire-project` workspace on [Sage's Seqera Platform](https://tower.sagebionetworks.org), under `-profile sage`.

| Run | Pipeline and revision | Params | Samplesheet | Inputs from | DAG-factory entry |
|---|---|---|---|---|---|
| SRA conversion | `nf-sra2fastq` v0.2.0 | none | `samplesheets/sra2fastq_<accession>.csv` | NCBI's `sra-pub-run-odp`, read in place | `namhub_processing_sra2fastq_<accession>` |
| Bulk RNA-seq | `nf-core/rnaseq` 3.26.0 | `params/rnaseq.yml` | `samplesheets/rnaseq.csv` | the converted FASTQs | `namhub_processing_rnaseq` |
| Bulk ATAC-seq | `nf-core/atacseq` 2.1.2, plus `conf/macs2_nolambda.config` | `params/atacseq.yml` | `samplesheets/atacseq.csv` | the converted FASTQs | `namhub_processing_atacseq` |
| scRNA-seq | `nf-core/scrnaseq` 4.2.0, `--aligner cellranger` | `params/scrnaseq.yml` | `samplesheets/scrnaseq.csv` | the converted FASTQs | `namhub_processing_scrnaseq` |
| 10x Multiome | `nf-core/scrnaseq` 4.2.0, `--aligner cellrangerarc` | `params/scrnaseq_arc.yml` | `samplesheets/scrnaseq_arc.csv` | the converted FASTQs | `namhub_processing_multiome` |
| TempO-Seq | this repository, `entry: temposeq` | `params/temposeq.yml` | `samplesheets/temposeq.csv` | the converted FASTQs | `namhub_processing_temposeq` |
| Per-cell QC | this repository, `entry: cell_qc` | `params/cell_qc.yml` | `samplesheets/cell_qc.csv` | the scRNA-seq and Multiome outputs on the workspace bucket | none |
| Cross-assay report | this repository, `entry: report` | `params/report.yml` | `samplesheets/report.csv` | every run's outputs on the workspace bucket | none |
| Doublet annotation, optional | `nf-core/scdownstream` at `9b46a2b66047781886d7b2f33dba63f586054872` | `params/scdownstream.yml` | `samplesheets/scdownstream.csv` | the scRNA-seq output on the workspace bucket | none |

[running.md](running.md) covers how the params files and DAG-factory entries relate, and how each run is launched.

## Status

`nf-core/atacseq`'s test profile completes on Seqera under `-profile sage`, which is the whole launch path proven once: launch rights, compute environment, container pulls and bucket writes. Everything else is configured and unlaunched.

## Where things are

- **[running.md](running.md)** — what the workspace needs, where the inputs come from, and how each one is launched.
- **[plan.md](plan.md)** — the spec: what each phase runs, what new code it writes, what is out of scope, and the decisions behind it.

The coverage table — one row per step in the centers' QC recipes, against what this repository does — is held outside the repository, with the source material it was written from. Ask the maintainer for a copy.
