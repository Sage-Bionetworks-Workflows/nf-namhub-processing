# Sequencing QC on Sage's Nextflow stack

A proof of concept for standardized sequencing QC on the stack Sage Bionetworks already runs: nf-core pipelines on Sage's Seqera Platform, with inputs staged from Synapse. It covers scRNA-seq, bulk RNA-seq, bulk ATAC-seq, 10x Multiome and TempO-Seq, and consolidates every assay's results into one MultiQC report. It will probably never reach production, and if it does it will look different.

The question behind it: how much of the QC one submitting lab did by hand can be reproduced with pipelines Sage already runs, with nf-core, or with other existing tools? The rule throughout: if Sage runs a pipeline, use it; if nf-core has one, use that; write new code only where neither covers the step. Four nf-core pipelines run unforked. The new code is one small Nextflow pipeline in this repository with three entries: `cell_qc` (per-cell thresholds over Cell Ranger output), `temposeq` (probe counting and EPA's QC metrics) and `report` (one MultiQC report across assays).

**Nothing here has run on Seqera yet.** Every run below is configured and none has been launched.

## The runs

Everything runs in the `complementaire-project` workspace on [Sage's Seqera Platform](https://tower.sagebionetworks.org), under `-profile sage`.

| Run | Pipeline and revision | Params | Samplesheet | Inputs from | DAG-factory entry |
|---|---|---|---|---|---|
| SRA conversion | `nf-sra2fastq`, `main` | none | `samplesheets/sra2fastq_<accession>.csv` | NCBI's `sra-pub-run-odp`, read in place | `namhub_processing_sra2fastq_<accession>` |
| Bulk RNA-seq | `nf-core/rnaseq` 3.26.0 | `params/rnaseq.yml` | `samplesheets/rnaseq.csv` | the converted FASTQs | `namhub_processing_rnaseq` |
| Bulk ATAC-seq | `nf-core/atacseq` 2.1.2, plus `conf/macs2_nolambda.config` | `params/atacseq.yml` | `samplesheets/atacseq.csv` | the converted FASTQs | `namhub_processing_atacseq` |
| scRNA-seq | `nf-core/scrnaseq` 4.2.0, `--aligner cellranger` | `params/scrnaseq.yml` | `samplesheets/scrnaseq.csv` | the converted FASTQs | `namhub_processing_scrnaseq` |
| 10x Multiome | `nf-core/scrnaseq` 4.2.0, `--aligner cellrangerarc` | `params/scrnaseq_arc.yml` | `samplesheets/scrnaseq_arc.csv` | the converted FASTQs | `namhub_processing_multiome` |
| TempO-Seq | this repository, `entry: temposeq` | `params/temposeq.yml` | `samplesheets/temposeq.csv` | the converted FASTQs | `namhub_processing_temposeq` |
| Per-cell QC | this repository, `entry: cell_qc` | `params/cell_qc.yml` | `samplesheets/cell_qc.csv` | the scRNA-seq and Multiome outputs on the workspace bucket | none |
| Cross-assay report | this repository, `entry: report` | `params/report.yml` | `samplesheets/report.csv` | every run's outputs on the workspace bucket | none |
| Doublet annotation, optional | `nf-core/scdownstream` at `9b46a2b66047781886d7b2f33dba63f586054872` | `params/scdownstream.yml` | `samplesheets/scdownstream.csv` | the scRNA-seq output on the workspace bucket | none |

The params files hold the science params only. `input` and `outdir` are supplied at launch, by hand or by the DAG factory. The DAG-factory entries in `orca-recipes/namhub_processing_configs.yaml` carry the same science params; when one changes, change the other. `cell_qc`, `report` and `scdownstream` address earlier runs' outputs directly rather than through a samplesheet in Synapse, so they are launched by hand and have no entry.

## What the workspace needs

| Item | Where it comes from |
|---|---|
| Launch rights in `complementaire-project` | The workflows team. Workspaces are provisioned by [nextflow-infra](https://github.com/Sage-Bionetworks-Workflows/nextflow-infra). |
| A `SYNAPSE_AUTH_TOKEN` workspace secret that can write to the project | The workflows team. `nf-synapse` reads it to stage samplesheets and to index outputs. |
| `refdata-gex-GRCh38-2020-A`, for the Cell Ranger run | NTAP's copy at `s3://ntap-add5-project-tower-bucket/reference/10x_references/`, read in place. It needs cross-account read from this workspace; `params/scrnaseq.yml` carries the fallback. |
| `refdata-cellranger-arc-GRCh38-2020-A-2.0.0`, for the Cell Ranger ARC run | Unpacked once under `s3://complementaire-project-tower-bucket/reference/10x_references/`, from [refdata-cellranger-arc-GRCh38-2020-A-2.0.0.tar.gz](https://cf.10xgenomics.com/supp/cell-arc/refdata-cellranger-arc-GRCh38-2020-A-2.0.0.tar.gz) (14.9 GB). No Sage workspace has one. |
| Write access to the workspace bucket | To put samplesheets and converted FASTQs there. |
| An `aws s3` route into the bucket, or a job that runs inside AWS | To unpack the ARC reference without pulling 14.9 GB through a laptop. |
| For command-line launches: the [`tw` CLI](https://github.com/seqeralabs/tower-cli/releases) and a personal access token | The token is created in the Seqera web UI. Never commit it. |

The bulk GRCh38 references (fasta, GTF, STAR and Bowtie2 indexes) come from `s3://sage-igenomes`, which `-profile sage` sets as `igenomes_base`. Nothing needs uploading for them.

## Inputs

The lab deposits are public in SRA, and SRA hands a run over as a `.sra` object: a container holding every read in each spot. That container is a transport format. It is read where it sits, converted, and never copied, kept or indexed; the FASTQs that come out of it are the artifact. [nf-sra2fastq](https://github.com/Sage-Bionetworks-Workflows/nf-sra2fastq) does the conversion, checking each FASTQ's read count and base count against the `.sra`'s own totals before publishing it, and writes the results to the workspace bucket. synindex then registers them in the project, so Synapse holds the record of every FASTQ a run consumed.

The `.sra` objects are read from `s3://sra-pub-run-odp`, NCBI's Open Data bucket, which sits in `us-east-1` alongside the compute `-profile sage` uses. Reading them over `s3://` rather than `https://` lets Nextflow fetch one run in parallel ranged parts; the runs here reach 17 GB, so the scheme matters more than the bucket. ENA's prebuilt FASTQs would skip the conversion entirely, but ENA drops technical reads: it has no copy of GSE260926's 24 bp ATAC barcode read, without which Cell Ranger ARC cannot run. SRA's normalized objects keep every read, which is why they are the source.

One conversion run per accession, each with its own samplesheet:

| Conversion samplesheet | Covers | Feeds |
|---|---|---|
| `sra2fastq_gse195688.csv` | SRR17818474, SRR17818473, SRR17818510 to SRR17818513 | `atacseq.csv`, `rnaseq.csv` |
| `sra2fastq_gse267139.csv` | SRR28982099 | `scrnaseq.csv` |
| `sra2fastq_gse260926.csv` | SRR28237197 to SRR28237200 | `scrnaseq_arc.csv` |
| `sra2fastq_gse268877.csv` | SRR29262059, SRR29262060, SRR29262073, SRR29262074, SRR29262102, SRR29262101 | `temposeq.csv` |

A conversion samplesheet's `sample` column is the run accession and its `sra` column is the object's S3 URI. The optional `library` and `lane` columns name the 10x library a run belongs to; given them, nf-sra2fastq publishes the run's FASTQs under 10x's `<library>_S1_L00<lane>_<read>_001.fastq.gz` convention instead of the read-index names. A single-read run publishes as `<sample>.fastq.gz`, with no read index.

The `reads` column is left unset throughout. It would declare which read is which, and nf-sra2fastq otherwise infers that from read length. For 10x v3 the inference can be ambiguous, and the pipeline stops rather than guess, which is the failure worth having: a mislabeled barcode read produces a plausible, wrong count matrix.

What each pipeline samplesheet draws on:

| Samplesheet | Source | Runs, in samplesheet row order |
|---|---|---|
| `atacseq.csv` | GSE195688, human BMP-treated ATAC | `BMP` replicate 1 is SRR17818474 (GSM5848465), replicate 2 is SRR17818473 (GSM5848466) |
| `rnaseq.csv` | GSE195688, library H9_T_44_rep1 (GSM5848444) | SRR17818510 to SRR17818513, one row per NextSeq lane; the pipeline merges them |
| `scrnaseq.csv` | GSE267139, E59 distal femur epiphysis (GSM8260792) | SRR28982099. R1 is the barcode read, sequenced at 150 bp; Cell Ranger uses its first 28 bases |
| `scrnaseq_arc.csv` | GSE260926, E59 distal femur | GEX SRR28237197 and SRR28237198 (GSM8128136), ATAC SRR28237199 and SRR28237200 (GSM8128137), one row per lane |
| `temposeq.csv` | GSE268877, three of the 23 samples | H12-Lonza-340-R3: SRR29262059, SRR29262060. F9-OAT-Tert-R1: SRR29262073, SRR29262074. C11-Par-ciPTEC-R1: SRR29262102, SRR29262101. One row per lane |

**GSE195688 goes first.** Converting it fills both `atacseq.csv` and `rnaseq.csv`, and its ATAC pair is the first real input of the project. Its FASTQs are indexed into Synapse folder `syn78578643`.

**The Multiome reads need care.** GSE260926's spots hold four reads, which SRA writes in read-index order: R1, R2, I1, I2 for GEX, and R1, R2 barcode, I1, R3 for ATAC. The Cell Ranger ARC path reads each library's name and each file's read identity from the file name, which is what the `library` and `lane` columns of `sra2fastq_gse260926.csv` are for: they put GEX and ATAC under separate library names. In `scrnaseq_arc.csv`, `gex` rows take R1 and R2 and leave `fastq_barcode` empty; `atac` rows take R1 as `fastq_1`, R3 as `fastq_2` and the R2 barcode read as `fastq_barcode`.

`cell_qc.csv`, `report.csv` and `scdownstream.csv` point at earlier runs' outputs on the workspace bucket, at the `outdir`s the commands below use. If an upstream run went through the DAG factory instead, its outputs are under `outputs/<output_prefix>_<samplesheet Synapse ID>_<run_number>/`; edit the paths to match. Check each path against the run's output before launching.

## Launching

Every run follows the same order: convert its source runs, put the samplesheet on the bucket, run the pipeline's test profile, then run the real data. Once a pipeline has run cleanly by hand, its DAG-factory entry takes over.

### From the command line

```bash
export TOWER_API_ENDPOINT=https://tower.sagebionetworks.org/api
export TOWER_ACCESS_TOKEN=<personal access token>
export TOWER_WORKSPACE_ID=<numeric ID of complementaire-project, from `tw workspaces list`>
BUCKET=s3://complementaire-project-tower-bucket
```

Launches go to the workspace's primary compute environment; add `--compute-env <name>` to choose another.

**1. Convert the source runs.** One launch per accession, reading the `.sra` objects where they sit. Its `outdir` is the path the downstream samplesheets already name.

```bash
GSE=gse195688
aws s3 cp samplesheets/sra2fastq_$GSE.csv $BUCKET/samplesheets/namhub-processing/sra2fastq_$GSE/

printf 'input: %s\noutdir: %s\n' \
    "$BUCKET/samplesheets/namhub-processing/sra2fastq_$GSE/sra2fastq_$GSE.csv" \
    "$BUCKET/outputs/sra2fastq_$GSE/" \
  | tw launch https://github.com/Sage-Bionetworks-Workflows/nf-sra2fastq --revision main \
      --profile sage --params-file -
```

The FASTQs land in `$BUCKET/outputs/sra2fastq_$GSE/fastq/`, with a manifest of each one's read length, MD5 and size beside them. A run whose FASTQs fail their checks publishes nothing, so a missing file is a failed conversion rather than a silent truncation. Index the FASTQs into Synapse once they are there, with `entry: synindex` on `nf-synapse` and the Synapse folder as `parent_id`.

**2. Put the samplesheet on the bucket.** The pipeline samplesheets address the converted FASTQs by their S3 paths, so this is a copy and nothing more.

```bash
RUN=atacseq
aws s3 cp samplesheets/$RUN.csv $BUCKET/samplesheets/namhub-processing/$RUN/$RUN.csv
```

**3. Run the test profile.** It exercises the pipeline, its containers and the workspace before any real data is involved.

```bash
printf 'outdir: %s\n' "$BUCKET/test/atacseq" \
  | tw launch https://github.com/nf-core/atacseq --revision 2.1.2 \
      --profile test,sage --config conf/macs2_nolambda.config --params-file -
```

**4. Run the real data.** The params file plus an `input` and an `outdir`:

```bash
{ cat params/atacseq.yml
  printf 'input: %s\noutdir: %s\n' \
    "$BUCKET/samplesheets/namhub-processing/atacseq/atacseq.csv" "$BUCKET/outputs/atacseq_GRCh38/"
} | tw launch https://github.com/nf-core/atacseq --revision 2.1.2 \
      --profile sage --config conf/macs2_nolambda.config --params-file -
```

`--config conf/macs2_nolambda.config` belongs to atacseq only: it is the lab's MACS2 `--nolambda`, which the pipeline exposes no parameter for. The other runs differ in the pipeline, revision, params file and `outdir`:

| Run | `tw launch` pipeline, `--revision` | `outdir` under `$BUCKET/outputs/` | Test-profile launch |
|---|---|---|---|
| rnaseq | `https://github.com/nf-core/rnaseq`, `3.26.0` | `rnaseq_GRCh38/` | `--profile test,sage`, `outdir` only |
| atacseq | `https://github.com/nf-core/atacseq`, `2.1.2` | `atacseq_GRCh38/` | as above |
| scrnaseq | `https://github.com/nf-core/scrnaseq`, `4.2.0` | `scrnaseq_GRCh38/` | `--profile test,sage`, with `aligner: cellranger` added to the params |
| scrnaseq_arc | `https://github.com/nf-core/scrnaseq`, `4.2.0` | `multiome_GRCh38/` | `--profile test,sage`, with the inputs the pipeline's own ARC test uses: `aligner: cellrangerarc`, `input: https://raw.githubusercontent.com/nf-core/scrnaseq/4.2.0/assets/cellrangerarc_samplesheet.csv`, `fasta: https://raw.githubusercontent.com/nf-core/test-datasets/modules/data/genomics/homo_sapiens/genome/chr21/sequence/genome.fasta`, `gtf: https://raw.githubusercontent.com/nf-core/test-datasets/modules/data/genomics/homo_sapiens/genome/chr21/sequence/chr21_gencode.gtf`, `protocol: auto`, `skip_cellbender: true` |
| temposeq | `https://github.com/Sage-Bionetworks-Workflows/nf-namhub-processing`, `main` | `temposeq/` | `--profile test,sage --stub-run`, `entry: temposeq` and `outdir` |
| cell_qc | `https://github.com/Sage-Bionetworks-Workflows/nf-namhub-processing`, `main` | `cell_qc/` | `--profile test,sage --stub-run`, `entry: cell_qc` and `outdir` |
| report | `https://github.com/Sage-Bionetworks-Workflows/nf-namhub-processing`, `main` | `report/` | `--profile test,sage --stub-run`, `entry: report` and `outdir` |
| scdownstream | `https://github.com/nf-core/scdownstream`, `9b46a2b66047781886d7b2f33dba63f586054872` | `scdownstream/` | `--profile test,sage`, `outdir` only |

This repository's pipeline is launched from its GitHub URL. Each `params/<entry>.yml` names its entry. Its `test` profile is a stub fixture: with `--stub-run` it checks the wiring and the workspace, not the science. `cell_qc`, `report` and `scdownstream` need no conversion of their own: they address earlier runs' outputs, so they skip step 1. Run them after the runs they read: `cell_qc` after scrnaseq and scrnaseq_arc, `scdownstream` after scrnaseq, and `report` last.

### From the Launchpad

The same three steps in the Seqera web UI, in the `complementaire-project` workspace:

- **Pipeline**: the GitHub URL from the table above, and its revision.
- **Config profiles**: `sage`, or `test,sage` for the test run.
- **Pipeline parameters**: the contents of `params/<run>.yml`, with `input` and `outdir` lines added. For a conversion run, the two lines of step 1.
- **Nextflow config**, under the advanced settings: for atacseq only, the contents of `conf/macs2_nolambda.config`.
- **Secrets**: `SYNAPSE_AUTH_TOKEN` for synindex.
- **Stub run**: on, for the test run of this repository's entries.

### Handing over to the DAG factory

Once a run has completed cleanly by hand, copy its entry from `orca-recipes/namhub_processing_configs.yaml` into a pull request to [orca-recipes](https://github.com/Sage-Bionetworks-Workflows/orca-recipes) `dags/bdf_poc_configs.yaml`. Fill in first: the samplesheet's Synapse ID after uploading it to Synapse, the Synapse folder synindex writes into, the `tower_conn_id` Airflow connection for the workspace (the orca-recipes maintainers create it), and for the entries that run this repository a release tag. The factory then runs SYNSTAGE, the pipeline under `-profile sage`, synindex and per-sample provenance on its own.

The factory's sequence is fixed, so it runs SYNSTAGE on every samplesheet. These samplesheets hold S3 paths rather than `syn://` URIs, which should make that step a pass-through. CHECK it on the first factory run: if SYNSTAGE rejects a samplesheet with nothing to stage, the entries need the step skipped rather than the samplesheets changed.

Two values to confirm rather than copy:

- `gencode: true` in `params/rnaseq.yml` follows the live `ntap_add5_rnaseq` entry, which pairs it with the NCBI GTF. Ask the workflows team whether that pairing is intended.
- `nxf_ver` for atacseq 2.1.2 is set to 23.10.1, which meets the pipeline's `>=23.04.0`. Confirm it on the manual launch.

## Repository layout

```
main.nf, nextflow.config, nextflow_schema.json   this repository's pipeline: cell_qc, temposeq and report entries
modules/local/<process>/main.nf                  one process each
bin/                                             cell_qc.R, build_probe_ref.sh, temposeq_count.sh, temposeq_qc.R
conf/macs2_nolambda.config                       the MACS2 override for nf-core/atacseq
conf/test.config                                 the stub-run test profile
assets/test/                                     tiny placeholder inputs for stub runs
params/<run>.yml                                 Seqera params for each nf-core run and each entry here
samplesheets/<run>.csv                           samplesheets of bucket paths, nf-core formats unchanged
samplesheets/sra2fastq_<accession>.csv           one per source accession, for the conversion runs
orca-recipes/namhub_processing_configs.yaml      DAG-factory entries
thresholds/jachim-2026.yml                       the lab's five per-nucleus thresholds
thresholds/epa-httr.yml                          EPA's six TempO-Seq QC flag defaults
multiqc/multiqc_config.yml                       the cross-assay report configuration
plan.md, validation.md                           the spec and the full-data comparisons
```

CI stub-runs each entry against the `test` profile and runs the pre-commit hygiene hooks in `.pre-commit-config.yaml` (`pre-commit install` to run them on every commit). It checks the wiring, not the science.

## Where the evidence lives

- **[plan.md](plan.md)**: the spec. What each phase runs, what new code it writes, what is out of scope, and the maintainer's decisions.
- **[validation.md](validation.md)**: the comparisons of full-data runs against the labs' deposits, specified and not run.

The coverage table is held outside the repository: one row per step in the centers' own QC recipes, saying what covers it here and whether that *matches*, *approximates*, is *not covered*, or is *added*. It answers "how much of their QC does this reproduce?"

Held with it is the source material everything was written from: a memo on how one submitting lab quality-controlled its deposits, the same question asked across six centers, surveys of what Sage and nf-core already run and of what Sage has written down about processing, and an annotated list of the centers' publications and grants. Ask the maintainer for a copy.
