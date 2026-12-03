# Running it

How each run is configured and launched. [README.md](README.md) says what the project is;
[plan.md](plan.md) is the spec behind it.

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

The params files hold the science params only. `input` and `outdir` are supplied at launch, by hand or by the DAG factory. The DAG-factory entries in `orca-recipes/namhub_processing_configs.yaml` carry the same science params; when one changes, change the other. `cell_qc`, `report` and `scdownstream` address earlier runs' outputs directly rather than through a samplesheet in Synapse, so they are launched by hand and have no entry.

## What the workspace needs

| Item | Where it comes from |
|---|---|
| Launch rights in `complementaire-project` | The workflows team. Workspaces are provisioned by [nextflow-infra](https://github.com/Sage-Bionetworks-Workflows/nextflow-infra). |
| A `SYNAPSE_AUTH_TOKEN` workspace secret that can write to the project | The workflows team. `nf-synapse` reads it to stage samplesheets and to index outputs. |
| `refdata-gex-GRCh38-2020-A`, for the Cell Ranger run | NTAP's copy at `s3://ntap-add5-project-tower-bucket/reference/10x_references/`, read in place. It needs cross-account read from this workspace; `params/scrnaseq.yml` carries the fallback. |
| `refdata-cellranger-arc-GRCh38-2020-A-2.0.0`, for the Cell Ranger ARC run | Unpacked once under `s3://complementaire-project-tower-bucket/reference/10x_references/`, from [refdata-cellranger-arc-GRCh38-2020-A-2.0.0.tar.gz](https://cf.10xgenomics.com/supp/cell-arc/refdata-cellranger-arc-GRCh38-2020-A-2.0.0.tar.gz) (14.9 GB). No Sage workspace has one. |
| The workspace's `complementaire-project` AWS credentials in Seqera | Data Explorer writes samplesheets to the bucket with them. |
| An `aws s3` route into the bucket, or a job that runs inside AWS | To unpack the ARC reference without pulling 14.9 GB through a laptop. |
| For `scripts/launch.sh`: the [`tw` CLI](https://github.com/seqeralabs/tower-cli/releases) and a personal access token | The token is created in the Seqera web UI. Never commit it. |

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

The `reads` column declares which read is which. It is set only on `sra2fastq_gse267139.csv`, where it has to be: that run's barcode read was sequenced to 150 bp, so the SRA types it biological alongside the cDNA read and no length tells the two apart. Everywhere else nf-sra2fastq infers the labels from each read's length and type, and stops rather than guess when the layout does not resolve, which is the failure worth having: a mislabeled barcode read produces a plausible, wrong count matrix.

The layout a run records is what the inference reads, and it is worth checking before a launch rather than after one. `vdb-dump -R 1 -C READ_LEN,READ_TYPE <accession>` prints it, which is the call nf-sra2fastq's `SRA_STAT` makes.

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

`cell_qc.csv`, `report.csv` and `scdownstream.csv` point at earlier runs' outputs on the workspace bucket, at the `outdir`s `scripts/launch.sh` uses. If an upstream run went through the DAG factory instead, its outputs are under `outputs/<output_prefix>_<samplesheet Synapse ID>_<run_number>/`; edit the paths to match. Check each path against the run's output before launching.

## Launching

### With `scripts/launch.sh`

```bash
scripts/launch.sh sra2fastq_gse267139
```

```bash
scripts/launch.sh --after <conversion run ID> scrnaseq
```

Each name is a run from the table below. For each, the script checks that every file on the workspace bucket its samplesheet names exists, refuses a run whose name is already submitted or running, uploads `samplesheets/<run>.csv` to `s3://complementaire-project-tower-bucket/samplesheets/namhub-processing/<run>/`, and launches the pipeline at its pinned revision under `-profile sage`, with `params/<run>.yml` plus `input` and `outdir`, and `conf/retries.config` ahead of any Nextflow config of the run's own. It then prints each run's status changes and failed tasks until every run has ended. `--after <run ID>` waits for that Seqera run to succeed before checking or launching anything, which is how a pipeline follows the conversion that feeds it. `--dry-run` runs the checks and prints the launches without making them.

`conf/retries.config` keeps the `sage` profile's task sizes and its larger retries for a task that was killed or crashed (the exit codes in the profile's `exit_status_scaling`), and stops the run on any other failure rather than repeating it five times.

The samplesheet goes up through Seqera Data Explorer, which writes with the workspace's own AWS credentials; a personal AWS role is refused by the bucket's KMS key. The script needs `tw` and `TOWER_ACCESS_TOKEN`, `TOWER_API_ENDPOINT` and `TOWER_WORKSPACE_ID` in the environment.

### Results in Synapse

Runs and their QC are recorded in the Synapse project [NAMHub processing test](https://www.synapse.org/Synapse:syn78863078), in two tables that `scripts/launch.sh` writes through `scripts/synapse_tables.py`:

- `runs` (syn78863194): one row per Seqera run, added at launch with the time Seqera received it, and its status and completion time set when it ends.
- `metrics` (syn78863197): one row per run, sample and metric, loaded when a run succeeds: MultiQC's general statistics for the nf-core runs, nf-sra2fastq's FASTQ manifest, and the `temposeq` and `cell_qc` tables. `threshold`, `passes` and `lab_value` are there for the lab's and EPA's numbers.

The project's Results wiki page is live queries of both tables, one section per assay; `uv run scripts/synapse_tables.py wiki` writes it. A run launched some other way is recorded with `uv run scripts/synapse_tables.py launched ...` and `... ended --run-id <run ID>`. `uv run scripts/synapse_tables.py sync` brings every run in the table that has not ended up to date with Seqera, recording each one that has ended; with `--wait` it repeats every ten minutes until every run has ended, so it can be left running in the background with `nohup`. `... refresh` does the same for every run, ended or not, so a change to how metrics are read reaches runs already recorded. The script needs Synapse credentials in `~/.synapseConfig` or `SYNAPSE_AUTH_TOKEN`.

### The runs, in order

| Run | Needs first |
|---|---|
| `sra2fastq_gse195688` | nothing |
| `atacseq`, `rnaseq` | `sra2fastq_gse195688` |
| `sra2fastq_gse267139` | nothing |
| `scrnaseq` | `sra2fastq_gse267139` |
| `sra2fastq_gse268877` | nothing |
| `temposeq` | `sra2fastq_gse268877` |
| `sra2fastq_gse260926` | nothing |
| `scrnaseq_arc` | `sra2fastq_gse260926`, and the Cell Ranger ARC reference unpacked on the bucket (see [What the workspace needs](#what-the-workspace-needs)) |
| `cell_qc` | `scrnaseq` and `scrnaseq_arc` |
| `scdownstream` | `scrnaseq` |
| `report` | `rnaseq`, `atacseq`, `scrnaseq` and `scrnaseq_arc` |

Before a conversion, check the read layout of each 10x run with `vdb-dump`, as described under [Inputs](#inputs).

### From the Launchpad

The same launch in the Seqera web UI, in the `complementaire-project` workspace:

| Run | Pipeline | Revision | `outdir` | Nextflow config | Pre-run script |
|---|---|---|---|---|---|
| `sra2fastq_<accession>` | `https://github.com/Sage-Bionetworks-Workflows/nf-sra2fastq` | `v0.2.0` | `outputs/sra2fastq_<accession>/` | `conf/retries.config` | `export NXF_VER=25.10.4` |
| `rnaseq` | `https://github.com/nf-core/rnaseq` | `3.26.0` | `outputs/rnaseq_GRCh38/` | `conf/retries.config` | none |
| `atacseq` | `https://github.com/nf-core/atacseq` | `2.1.2` | `outputs/atacseq_GRCh38/` | `conf/retries.config`, then `conf/macs2_nolambda.config` | none |
| `scrnaseq` | `https://github.com/nf-core/scrnaseq` | `4.2.0` | `outputs/scrnaseq_GRCh38/` | `conf/retries.config` | none |
| `scrnaseq_arc` | `https://github.com/nf-core/scrnaseq` | `4.2.0` | `outputs/multiome_GRCh38/` | `conf/retries.config` | none |
| `temposeq`, `cell_qc`, `report` | `https://github.com/Sage-Bionetworks-Workflows/nf-namhub-processing` | `v0.1.0` | `outputs/<run>/` | `conf/retries.config` | `export NXF_VER=25.10.4` |
| `scdownstream` | `https://github.com/nf-core/scdownstream` | `9b46a2b66047781886d7b2f33dba63f586054872` | `outputs/scdownstream/` | `conf/retries.config` | none |

Every `outdir` is under `s3://complementaire-project-tower-bucket/`. The compute environment runs Nextflow 25.10.2, which nf-sra2fastq refuses; the pre-run script sets 25.10.4.

- **Samplesheet**: upload `samplesheets/<run>.csv` in Data Explorer, to `complementaire-project-tower-bucket` under `samplesheets/namhub-processing/<run>/`.
- **Config profiles**: `sage`.
- **Pipeline parameters**: the contents of `params/<run>.yml`, if the run has one, plus `input: s3://complementaire-project-tower-bucket/samplesheets/namhub-processing/<run>/<run>.csv` and `outdir` from the table.
- **Nextflow config**, under the advanced settings: the contents of the files named in the table, in that order.
- **Pre-run script**, under the advanced settings: as in the table.

A pipeline's test profile runs with **Config profiles** `test,sage` and only `outdir` set; this repository's entries take `entry` as well and run with **Stub run** on, because their `test` profile is a stub fixture.

### Handing over to the DAG factory

Once a run has completed cleanly by hand, copy its entry from `orca-recipes/namhub_processing_configs.yaml` into a pull request to [orca-recipes](https://github.com/Sage-Bionetworks-Workflows/orca-recipes) `dags/bdf_poc_configs.yaml`. Fill in first: the samplesheet's Synapse ID after uploading it to Synapse, the Synapse folder synindex writes into, and the `tower_conn_id` Airflow connection for the workspace (the orca-recipes maintainers create it). The factory then fetches the samplesheet from Synapse to the bucket, and runs SYNSTAGE, the pipeline under `-profile sage`, synindex and per-sample provenance on its own.

The factory's sequence is fixed, so it runs SYNSTAGE on every samplesheet. These samplesheets hold S3 paths rather than `syn://` URIs, which should make that step a pass-through. CHECK it on the first factory run: if SYNSTAGE rejects a samplesheet with nothing to stage, the entries need the step skipped rather than the samplesheets changed.

Two values to confirm rather than copy:

- `gencode: true` in `params/rnaseq.yml` follows the live `ntap_add5_rnaseq` entry, which pairs it with the NCBI GTF. Ask the workflows team whether that pairing is intended.
- `nxf_ver` for atacseq 2.1.2 is set to 23.10.1, which meets the pipeline's `>=23.04.0`. The hand launches run it on the compute environment's 25.10.2.

## Repository layout

```
main.nf, nextflow.config, nextflow_schema.json   this repository's pipeline: cell_qc, temposeq and report entries
modules/local/<process>/main.nf                  one process each
bin/                                             cell_qc.R, build_probe_ref.sh, temposeq_count.sh, temposeq_qc.R
conf/macs2_nolambda.config                       the MACS2 override for nf-core/atacseq
conf/nxf_25.10.4.pre-run.sh                      the pre-run script that sets NXF_VER for Seqera launches
conf/retries.config                              retries only killed or crashed tasks, on every launch
scripts/launch.sh                                launches runs on Seqera and watches them
scripts/synapse_tables.py                        records runs and their metrics in Synapse, and writes the Results page
conf/test.config                                 the stub-run test profile
assets/test/                                     tiny placeholder inputs for stub runs
params/<run>.yml                                 Seqera params for each nf-core run and each entry here
samplesheets/<run>.csv                           samplesheets of bucket paths, nf-core formats unchanged
samplesheets/sra2fastq_<accession>.csv           one per source accession, for the conversion runs
orca-recipes/namhub_processing_configs.yaml      DAG-factory entries
thresholds/jachim-2026.yml                       the lab's five per-nucleus thresholds
thresholds/epa-httr.yml                          EPA's six TempO-Seq QC flag defaults
multiqc/multiqc_config.yml                       the cross-assay report configuration
plan.md, running.md                              the spec and the launch steps
```

CI stub-runs each entry against the `test` profile and runs the pre-commit hygiene hooks in `.pre-commit-config.yaml` (`pre-commit install` to run them on every commit). It checks the wiring, not the science.
